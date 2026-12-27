import ReaderCore
import ReaderState
import SwiftUI

// How far, in points of finger travel, a swipe past the first or last article must go to close it.
private let closeDistance: CGFloat = 96

/// How far the article follows a pull past its end: less and less the further it goes.
private func pullStretch(_ travel: CGFloat) -> CGFloat {
  160 * (1 - exp(-travel / 160))
}

/// The open article: the list's articles side by side, the open one in view. Swiping sideways
/// opens the next or previous one; swiping on past the first or last closes it. The top bar shows
/// the title of the article in view, and the bottom bar has filters, star, read, share and the
/// original.
struct ArticleScreen: View {
  @Environment(AppModel.self) private var app
  @State private var pageId: String?
  @State private var turns = PageTurns()
  @State private var scrolling = false
  // The screen can open while the drawn state still holds the article before, or none; it is blank
  // until its own arrives.
  @State private var arrived = false
  @State private var overscroll: CGFloat = 0
  @State private var dragging = false
  // The page most in view, which the bar's title follows during a swipe.
  @State private var shownIndex = -1

  var body: some View {
    let state = app.state
    let view = app.view
    let upToDate = state.currentId == app.model.state.currentId
    let current = arrived || upToDate ? view.current : nil
    let rows =
      current.map { entry in
        view.visible.contains { row in row.id == entry.id } ? view.visible : [entry]
      } ?? []
    let feedsById = Dictionary(state.feeds.map { feed in (feed.id, feed) }) { first, _ in first }
    let title = (rows.indices.contains(shownIndex) ? rows[shownIndex] : current)?.title ?? ""
    ScrollView(.horizontal) {
      LazyHStack(spacing: 0) {
        ForEach(rows, id: \.id) { entry in
          ArticlePage(
            entry: entry, feedTitle: feedsById[entry.feedId]?.title ?? "",
            bodyHtml: state.bodyId == entry.id ? state.body : state.aheadBodies[entry.id]
          )
          .containerRelativeFrame([.horizontal, .vertical])
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.paging)
    .scrollPosition(id: $pageId)
    .scrollIndicators(.hidden)
    .ignoresSafeArea(edges: .bottom)
    .onScrollGeometryChange(for: CGFloat.self) { geometry in
      let offset = geometry.contentOffset.x + geometry.contentInsets.leading
      let end = geometry.contentSize.width - geometry.containerSize.width
      return offset < 0 ? offset : max(0, offset - end)
    } action: { _, past in
      overscroll = past
    }
    .onScrollGeometryChange(for: Int.self) { geometry in
      let width = geometry.containerSize.width
      let offset = geometry.contentOffset.x + geometry.contentInsets.leading
      return width > 0 ? Int((offset / width).rounded()) : -1
    } action: { _, index in
      shownIndex = index
    }
    .onScrollPhaseChange { before, after, context in
      dragging = after == .interacting
      scrolling = after != .idle
      if before == .interacting, abs(overscroll) >= closeDistance {
        app.closeArticle()
      }
      // Where the scroll is, since `pageId` can still be a step behind it.
      let width = context.geometry.containerSize.width
      let offset = context.geometry.contentOffset.x + context.geometry.contentInsets.leading
      let index = width > 0 ? Int((offset / width).rounded()) : -1
      turn(rows, shown: rows.indices.contains(index) ? rows[index].id : pageId)
    }
    .overlay(alignment: overscroll < 0 ? .leading : .trailing) {
      CloseMarker(travel: abs(overscroll), pointing: overscroll < 0 ? .leading : .trailing)
    }
    .sensoryFeedback(.impact(weight: .light), trigger: abs(overscroll) >= closeDistance) {
      _, _ in dragging
    }
    .onChange(of: [state.currentId] + rows.map(\.id), initial: true) {
      arrived = arrived || upToDate
      turn(rows, shown: pageId)
    }
    .onChange(of: current == nil && upToDate) { _, gone in
      if gone {
        app.closeArticle()
      }
    }
    .accessibilityAction(named: Copy.previousArticle) { app.step(-1) }
    .accessibilityAction(named: Copy.nextArticle) { app.step(1) }
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let current {
        ArticleToolbar(entry: current, title: title)
      }
    }
  }

  /// The one place where the pager and the reader move each other; see ``PageTurns``.
  private func turn(_ rows: [Entry], shown: String?) {
    let move = turns.next(
      scrolling: scrolling, shown: shown ?? "", rows: rows.map(\.id), drawn: app.state.currentId,
      open: app.model.state.currentId)
    switch move {
    case .stay: break
    case .show(let id): pageId = id
    case .open(let id): app.openEntry(id)
    }
  }
}

/// The round marker at the edge a swipe past either end pulls from: it grows in, and turns over
/// in the accent color once letting go would close the article.
private struct CloseMarker: View {
  let travel: CGFloat
  let pointing: HorizontalEdge

  var body: some View {
    let progress = min(travel / closeDistance, 1)
    let past = travel >= closeDistance
    Image(systemName: pointing == .leading ? "chevron.left" : "chevron.right")
      .font(.headline)
      .foregroundStyle(past ? .white : .secondary)
      .rotationEffect(.degrees(past ? 180 : 0))
      .frame(width: 40, height: 40)
      .background(Circle().fill(past ? Color.accentColor : Color(.secondarySystemBackground)))
      .shadow(radius: 2, y: 1)
      .scaleEffect(0.5 + progress / 2)
      .opacity(Double(progress))
      .padding(.horizontal, max(8, pullStretch(travel) / 2 - 20))
      .animation(.snappy, value: past)
      .accessibilityLabel(past ? Copy.releaseToClose : "")
      .accessibilityHidden(!past)
      .allowsHitTesting(false)
  }
}

/// The article's bars: the title of the article in view at the top, and at the bottom its filters
/// (when it has any), star, read, share and the original.
private struct ArticleToolbar: ToolbarContent {
  @Environment(AppModel.self) private var app
  @Environment(\.readingFont) private var readingFont
  let entry: Entry
  let title: String

  var body: some ToolbarContent {
    let state = app.state
    let view = app.view
    let filters = view.filters.of(entry)
    let read = state.shownRead(entry)
    ToolbarItem(placement: .principal) {
      Text(title)
        .font(readingFont.font(size: 15, relativeTo: .subheadline).weight(.semibold))
        .lineLimit(2)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .contentTransition(.opacity)
        .animation(.easeOut(duration: 0.15), value: title)
        .accessibilityAddTraits(.isHeader)
    }
    ToolbarItemGroup(placement: .bottomBar) {
      if !filters.isEmpty, state.selection != .starred {
        let off = filters.anyOff(state.settings)
        Button {
          app.sheet = .filters
        } label: {
          Image(systemName: "line.3.horizontal.decrease")
            .dueDot(off)
        }
        .accessibilityLabel(off ? Copy.filtersSomeOff : Copy.filters)
      }
      Button {
        app.model.toggleStar()
      } label: {
        Label(Copy.star, systemImage: entry.starred ? "star.fill" : "star")
      }
      .tint(entry.starred ? Color.star : nil)
      .accessibilityAddTraits(entry.starred ? .isSelected : [])
      .sensoryFeedback(.selection, trigger: entry.starred)
      Button {
        app.model.toggleRead()
      } label: {
        Label(
          read ? Copy.markUnread : Copy.markRead,
          systemImage: read ? "envelope.badge" : "envelope.open")
      }
    }
    ToolbarSpacer(.flexible, placement: .bottomBar)
    if let link = URL(string: entry.url), link.scheme == "https" {
      ToolbarItemGroup(placement: .bottomBar) {
        ShareLink(item: link, subject: Text(entry.title)) {
          Label(Copy.share, systemImage: "square.and.arrow.up")
        }
        Button {
          app.open(link)
        } label: {
          Label(Copy.openOriginal, systemImage: "safari")
        }
      }
    }
  }
}

/// One article's page: its details, lead picture and body in a web view, in the reading font.
/// Before its body loads it shows the details alone.
private struct ArticlePage: View {
  @Environment(AppModel.self) private var app
  @Environment(\.readingFont) private var readingFont
  let entry: Entry
  let feedTitle: String
  let bodyHtml: String?

  var body: some View {
    HTMLView(
      html: articleDocument(
        entry: entry, feedTitle: feedTitle, body: bodyHtml ?? "", font: readingFont),
      onLink: { url in app.open(url) })
  }
}

/// The open article's filters in a sheet: its sections, then one row of topics per group.
struct ArticleFiltersSheet: View {
  @Environment(AppModel.self) private var app
  @State private var height: CGFloat = 300

  var body: some View {
    let state = app.state
    let view = app.view
    VStack(alignment: .leading, spacing: 12) {
      Label(Copy.filters, systemImage: "line.3.horizontal.decrease")
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
      if let entry = view.current {
        let filters = view.filters.of(entry)
        let ids = [filters.feedId]
        FilterRows(
          sections: filters.sections.map { section in
            FilterChipItem(
              id: section.place, label: section.label, count: nil,
              state: sectionState(state.settings, ids, section.place)
            ) {
              app.model.toggleSection(ids, section.place, fromArticle: true)
            }
          },
          topics: filters.topics.map { row in
            row.map { topic in
              FilterChipItem(
                id: topic.lowercased(), label: topic, count: nil,
                state: topicState(state.settings, ids, topic)
              ) {
                app.model.toggleTopic(ids, topic, fromArticle: true)
              }
            }
          })
      }
      Text(Copy.filtersHint)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(20)
    .padding(.top, 8)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.height
    } action: { measured in
      height = measured
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .presentationDetents([.height(height)])
    .presentationDragIndicator(.visible)
  }
}
