import ReaderCore
import ReaderState
import ReaderSync
import SwiftUI

/// When an article was posted: the time today, else the month and day.
private func age(_ published: Int64) -> String {
  let date = Date(timeIntervalSince1970: Double(published) / 1000)
  return Calendar.current.isDateInToday(date)
    ? date.formatted(date: .omitted, time: .shortened)
    : date.formatted(.dateTime.month(.abbreviated).day())
}

/// One article in the list: its feed and time, title in the reading font (dimmed once read),
/// excerpt, topics and thumbnail.
struct ArticleRow: View {
  /// The article.
  let entry: Entry
  /// Its feed, if still followed.
  let feed: Feed?
  /// Whether it shows as read.
  let read: Bool
  /// Its topics, commonest in the view first.
  let topics: [String]
  /// Whether the filters hide it, shown because filtered articles are showing.
  let filtered: Bool

  @Environment(\.readingFont) private var readingFont
  @ScaledMetric(relativeTo: .body) private var thumbnailSide: CGFloat = 68

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          if let feed {
            FeedIcon(feed: feed, size: 16)
          }
          Text(feed?.title ?? "")
            .lineLimit(1)
          if entry.dated {
            Text("·")
            Text(age(entry.published))
              .fixedSize()
          }
          Spacer(minLength: 0)
          if entry.starred {
            Image(systemName: "star.fill")
              .foregroundStyle(Color.star)
              .imageScale(.small)
              .accessibilityLabel(Copy.starred)
          }
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        Text(entry.title)
          .font(readingFont.font(size: 17, relativeTo: .headline).weight(.semibold))
          .foregroundStyle(read ? Color.readTitle : .primary)
          .fixedSize(horizontal: false, vertical: true)
        if !entry.excerpt.isEmpty {
          Text(entry.excerpt)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(entry.imageUrl.isEmpty ? 3 : 2)
        }
        if !topics.isEmpty {
          Text(topics.joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(Color.readTitle)
            .lineLimit(1)
        }
      }
      if !entry.imageUrl.isEmpty {
        RemoteImage(address: entry.imageUrl) {
          Color(.secondarySystemFill)
        }
        .frame(width: thumbnailSide, height: thumbnailSide)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.top, 20)
        .accessibilityHidden(true)
      }
    }
    .padding(.vertical, 4)
    .opacity(filtered ? 0.55 : 1)
    .accessibilityElement(children: .combine)
    .accessibilityValue(read ? "" : Copy.unreadMark)
  }
}

/// A view's article list: large title, rows with swipe actions, pull to refresh, and the bottom
/// bar with show filtered, show read, the status and mark all as read.
struct ArticleListScreen: View {
  @Environment(AppModel.self) private var app
  @State private var confirmingMarkAll = false

  var body: some View {
    let state = app.state
    let view = app.view
    let feedsById = Dictionary(state.feeds.map { feed in (feed.id, feed) }) { first, _ in first }
    let shownFeed: Feed? =
      if case .feedView(let id) = state.selection { feedsById[id] } else { nil }
    let problem = problemText(code: shownFeed?.error ?? "")
    ScrollViewReader { scroller in
      List {
        if !problem.isEmpty {
          Label(problem, systemImage: "exclamationmark.triangle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .listRowBackground(Color.star.opacity(0.12))
        }
        ForEach(view.visible, id: \.id) { entry in
          let read = state.shownRead(entry)
          Button {
            app.openEntry(entry.id)
          } label: {
            ArticleRow(
              entry: entry, feed: feedsById[entry.feedId], read: read,
              topics: articleTopics(entry.categories, view.topicOrder),
              filtered: view.shownFiltered.contains(entry.id))
          }
          .tint(.primary)
          .listRowBackground(entry.id == state.currentId ? Color.accentSoft : nil)
          .swipeActions(edge: .leading) {
            Button {
              app.model.toggleReadFor(entry.id)
            } label: {
              Label(
                read ? Copy.markUnread : Copy.markRead,
                systemImage: read ? "envelope.badge" : "envelope.open")
            }
            .tint(.accentColor)
          }
          .swipeActions(edge: .trailing) {
            Button {
              app.model.toggleStarFor(entry.id)
            } label: {
              Label(Copy.star, systemImage: entry.starred ? "star.slash" : "star")
            }
            .tint(.star)
          }
          .id(entry.id)
        }
      }
      .listStyle(.plain)
      .overlay {
        if view.visible.isEmpty {
          EmptyList(firstRun: state.feeds.isEmpty)
        }
      }
      .onChange(of: listKey(state, view)) {
        if let first = view.visible.first {
          scroller.scrollTo(first.id, anchor: .top)
        }
      }
    }
    .navigationTitle(viewTitleText(view.viewTitle))
    .navigationBarTitleDisplayMode(.large)
    .refreshable { await app.refreshView() }
    .sensoryFeedback(.success, trigger: state.refreshesEnded)
    .accessibilityAction(named: Copy.refresh) {
      Task { await app.refreshView() }
    }
    .toolbar(state.feeds.isEmpty ? .hidden : .automatic, for: .bottomBar)
    .toolbar {
      if !state.feeds.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            app.sheet = .settings
          } label: {
            Label(Copy.settings, systemImage: "slider.horizontal.3")
          }
        }
      }
      ToolbarItemGroup(placement: .bottomBar) {
        if view.filtersHide {
          Toggle(
            isOn: Binding(
              get: { state.showFiltered }, set: { next in app.model.setShowFiltered(next) })
          ) {
            Label(
              Copy.showFiltered,
              systemImage: "line.3.horizontal.decrease")
          }
        }
        Toggle(
          isOn: Binding(get: { !state.unreadOnly }, set: { next in app.model.setUnreadOnly(!next) })
        ) {
          Label(Copy.showRead, systemImage: state.unreadOnly ? "eye.slash" : "eye")
        }
      }
      ToolbarSpacer(.flexible, placement: .bottomBar)
      ToolbarItem(placement: .bottomBar) {
        ListStatus()
      }
      ToolbarSpacer(.flexible, placement: .bottomBar)
      ToolbarItem(placement: .bottomBar) {
        Button {
          confirmingMarkAll = true
        } label: {
          Label(Copy.markAllRead, systemImage: "checkmark.circle")
        }
        .disabled(!view.canMarkAllRead)
        .confirmationDialog(
          Copy.markAllRead, isPresented: $confirmingMarkAll, titleVisibility: .hidden
        ) {
          Button(Copy.markAllRead) {
            app.model.markAllRead()
          }
        }
      }
    }
  }

  // The list goes back to its top for another view, sort or unread only, and when a refresh ends.
  private func listKey(_ state: ReaderState, _ view: ReaderView) -> String {
    "\(viewKey(state.selection))|\(state.unreadOnly)|\(view.viewSettings.sort)|\(state.refreshesEnded)"
  }
}

/// The middle of the list's bottom bar, as Mail's "Updated" line: the logo, which broadcasts while
/// feeds are checked and carries the refresh dot, with the unread count and, when feeds are due,
/// that they are. Tapping it checks the view's feeds.
private struct ListStatus: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let state = app.state
    RefreshSuggestion(state: state) { suggested in
      Button {
        Task { await app.refreshView() }
      } label: {
        HStack(spacing: 8) {
          Logo(loading: app.busy || app.refreshing, labeled: false)
            .frame(width: 22, height: 22)
            .dueDot(suggested)
          VStack(alignment: .leading, spacing: 0) {
            Text(unreadLine(state))
              .font(.footnote.weight(.medium))
              .foregroundStyle(.primary)
            if suggested {
              Text(Copy.refreshSuggested)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
          }
          .lineLimit(1)
        }
        .fixedSize()
        .padding(.horizontal, 6)
      }
      .disabled(app.refreshing)
      .accessibilityLabel(unreadLine(state))
      .accessibilityValue(suggested ? Copy.refreshSuggested : "")
      .accessibilityHint(Copy.refresh)
    }
  }

  private func unreadLine(_ state: ReaderState) -> String {
    let view = app.view
    let count: Int =
      switch state.selection {
      case .all: view.unreadTotal
      case .starred: view.baseEntries.count { entry in !entry.read }
      case .folder, .feedView:
        view.viewFeedIds.reduce(0) { total, id in total + (view.unreadByFeed[id] ?? 0) }
      }
    return Copy.unread(count)
  }
}

/// What a list with no articles shows: on first run, how to start, and sign-in for someone whose
/// feeds are in an account; signed in while the account's feeds arrive, that they are coming.
private struct EmptyList: View {
  @Environment(AppModel.self) private var app
  @Environment(\.readingFont) private var readingFont
  /// Whether no feed is followed yet.
  let firstRun: Bool

  private var signInButtons: some View {
    ForEach(AccountProvider.allCases, id: \.self) { provider in
      ProviderButton(provider: provider) { app.signIn(with: provider) }
    }
  }

  var body: some View {
    let sync = app.syncUi
    let report = sync.report
    let arriving =
      report.signedIn && !report.feedsKnown
      && [.connecting, .syncing, .synced].contains(report.status)
    if !firstRun {
      ContentUnavailableView {
        Image(systemName: "tray")
          .font(.system(size: 60, weight: .light))
          .foregroundStyle(Color.readTitle)
          .accessibilityLabel(Copy.noEntries)
      }
    } else if arriving {
      ContentUnavailableView {
        Logo(loading: true)
          .frame(width: 48, height: 48)
      } description: {
        Text(Copy.syncSyncing)
      }
    } else {
      ContentUnavailableView {
        Label {
          Text(Copy.emptyTitle)
            .font(readingFont.font(size: 28, relativeTo: .title).weight(.bold))
        } icon: {
          Logo()
            .frame(width: 56, height: 56)
        }
      } description: {
        Text(Copy.emptyBody)
      } actions: {
        Button(Copy.addFeed) {
          app.sheet = .add
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        if !sync.signedIn && app.signInAvailable {
          VStack(spacing: 8) {
            Text("\(Copy.firstRunSignInLine) \(Copy.firstRunSignIn).")
              .font(.subheadline)
              .multilineTextAlignment(.center)
              .foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 8) { signInButtons }
              VStack(spacing: 12) { signInButtons }
            }
          }
          .padding(.top, 24)
          .onChange(of: sync.signInProblem) { _, problem in
            // there is no room here for why sign-in failed; the account screen says it
            if problem != nil && !app.path.contains(.account) {
              app.show(.account)
            }
          }
        }
        Button(Copy.contactUs) {
          app.show(.contact)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.top, 16)
      }
    }
  }
}
