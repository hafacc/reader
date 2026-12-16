import ReaderCore
import ReaderState
import ReaderSync
import SwiftUI

/// Shows `content` with whether a refresh would help now (see ReaderCore's `refreshSuggestedAt`),
/// turning on by itself when that time comes.
struct RefreshSuggestion<Content: View>: View {
  /// The reader's state.
  let state: ReaderState
  /// What shows, given whether a refresh is suggested.
  @ViewBuilder let content: (Bool) -> Content

  var body: some View {
    let suggestedAt = refreshSuggestedAt(state)
    let date =
      suggestedAt == Int64.max
      ? Date.distantFuture : Date(timeIntervalSince1970: Double(suggestedAt) / 1000)
    // An explicit schedule's context gives its entry's date, not the time now.
    TimelineView(.explicit([date])) { _ in
      content(Date.now >= date)
    }
  }
}

/// The feed list, the root of the app: All items, Starred, groups with their feeds, loose feeds,
/// then Contact us, Feedback, sync and Add feed. Pulling it down checks every feed.
struct FeedsScreen: View {
  @Environment(AppModel.self) private var app
  @State private var collapsed = Set<String>()

  var body: some View {
    let state = app.state
    let view = app.view
    List {
      Section {
        FeedRowButton(
          label: Copy.allItems, count: view.unreadTotal,
          icon: { Image(systemName: "tray.full").foregroundStyle(Color.accentColor) },
          action: { app.pick(.all) })
        FeedRowButton(
          label: Copy.starred, count: view.starredCount,
          icon: { Image(systemName: "star").foregroundStyle(Color.star) },
          action: { app.pick(.starred) })
      }
      let rows = sidebarRows(state, view)
      if !rows.isEmpty {
        Section {
          ForEach(rows, id: \.selection) { row in
            if case .folder(let name) = row.selection {
              GroupRow(
                name: name, count: row.count, expanded: !collapsed.contains(name),
                failing: groupFailing(view, name),
                open: { app.pick(row.selection) },
                toggle: { toggle(name) })
            } else if let feed = row.feed, !(row.nested && collapsed.contains(feed.folder)) {
              FeedRowButton(
                label: row.label, count: row.count, problem: problemText(code: feed.error),
                icon: {
                  FeedIcon(feed: feed) {
                    Task { await app.model.refreshIcon(feed.id) }
                  }
                },
                action: { app.pick(row.selection) }
              )
              .padding(.leading, row.nested ? 28 : 0)
            }
          }
        }
      }
      Section {
        FeedRowButton(
          label: Copy.contactUs, count: 0,
          icon: { Image(systemName: "envelope").foregroundStyle(.secondary) },
          action: { app.show(.contact) })
        FeedRowButton(
          label: Copy.feedback, count: 0,
          icon: { Image(systemName: "bubble.left").foregroundStyle(.secondary) },
          action: { app.open(SyncConfig.feedbackURL) })
        SyncRow()
        FeedRowButton(
          label: Copy.addFeed, count: 0,
          icon: { Image(systemName: "plus").foregroundStyle(Color.accentColor) },
          action: { app.sheet = .add })
      }
    }
    .listStyle(.insetGrouped)
    .navigationTitle(Copy.feeds)
    .refreshable { await app.refreshAll() }
    .toolbar {
      ToolbarItem(placement: .topBarLeading) {
        RefreshSuggestion(state: state) { suggested in
          Button {
            app.goHome()
          } label: {
            Logo(loading: app.busy, labeled: false)
              .frame(width: 28, height: 28)
              .dueDot(suggested)
          }
          .accessibilityLabel(Copy.appName)
          .accessibilityValue(suggested ? Copy.refreshSuggested : "")
          .accessibilityHint(Copy.goHomeHint)
        }
      }
    }
  }

  private func toggle(_ name: String) {
    if collapsed.contains(name) {
      collapsed.remove(name)
    } else {
      collapsed.insert(name)
    }
  }

  private func groupFailing(_ view: ReaderView, _ name: String) -> Bool {
    view.tree.contains { item in
      if case .group(let groupName, _, let failing, _) = item {
        groupName == name && failing
      } else {
        false
      }
    }
  }
}

/// One row of the feed list: an icon, a name, a failure mark and the unread count.
private struct FeedRowButton<Icon: View>: View {
  let label: String
  let count: Int
  var problem = ""
  @ViewBuilder let icon: () -> Icon
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 12) {
        icon()
          .frame(width: 24)
        Text(label)
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 8)
        if !problem.isEmpty {
          Image(systemName: "exclamationmark.circle")
            .foregroundStyle(.secondary)
            .imageScale(.small)
            .accessibilityLabel(problem)
        }
        if count > 0 {
          Text(count, format: .number)
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .contentShape(.rect)
    }
    .tint(.primary)
    .accessibilityElement(children: .combine)
  }
}

/// A group's row: opens the group, with a chevron that shows or hides its feeds.
private struct GroupRow: View {
  let name: String
  let count: Int
  let expanded: Bool
  let failing: Bool
  let open: () -> Void
  let toggle: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Button(action: open) {
        HStack(spacing: 12) {
          Image(systemName: "folder")
            .foregroundStyle(Color.accentColor)
            .frame(width: 24)
          Text(name)
            .foregroundStyle(.primary)
            .lineLimit(1)
          Spacer(minLength: 8)
          if count > 0 {
            Text(count, format: .number)
              .font(.callout.monospacedDigit())
              .foregroundStyle(.secondary)
          }
        }
        .contentShape(.rect)
      }
      .buttonStyle(.borderless)
      .tint(.primary)
      .accessibilityElement(children: .combine)
      Button(action: toggle) {
        Image(systemName: "chevron.right")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
          .rotationEffect(.degrees(expanded ? 90 : 0))
          .frame(width: 28, height: 28)
          .contentShape(.rect)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel(name)
      .accessibilityValue(expanded ? Copy.expanded : Copy.collapsed)
    }
    .animation(.default, value: expanded)
  }
}

/// The sync row: the account's picture and status when signed in, else the way to sign in.
private struct SyncRow: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let report = app.syncUi.report
    FeedRowButton(
      label: syncStatusText(report.status),
      count: 0,
      icon: {
        if report.email.isEmpty {
          Image(systemName: syncStatusSymbol(report.status))
            .foregroundStyle(syncStatusColor(report.status))
        } else {
          AccountAvatar(
            email: report.email, photoUrl: report.photoUrl, status: report.status, size: 24)
        }
      },
      action: { app.syncClicked() })
  }
}
