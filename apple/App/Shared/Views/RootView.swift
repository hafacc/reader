import ReaderCore
import ReaderState
import SwiftUI

/// The app's one window: the navigation stack from the feed list, its sheets, and the loading
/// screen over everything while what can still change the lists loads.
struct RootView: View {
  @Environment(AppModel.self) private var app
  @Environment(\.scenePhase) private var scenePhase

  var body: some View {
    @Bindable var app = app
    NavigationStack(path: Binding(get: { app.path }, set: { next in app.setPath(next) })) {
      FeedsScreen()
        .navigationDestination(for: Route.self) { route in
          switch route {
          case .list: ArticleListScreen()
          case .article: ArticleScreen()
          case .account: AccountScreen()
          case .contact: ContactScreen()
          case .privacy: PolicyScreen(policy: .privacy)
          case .terms: PolicyScreen(policy: .terms)
          }
        }
    }
    .sheet(item: $app.sheet) { sheet in
      Group {
        switch sheet {
        case .settings: SettingsSheet()
        case .add: AddFeedSheet()
        case .filters: ArticleFiltersSheet()
        }
      }
      .environment(\.readingFont, app.readingFont)
    }
    .fullScreenCover(item: $app.webPage) { page in
      SafariView(url: page.url)
        .ignoresSafeArea()
    }
    .overlay(alignment: .bottom) {
      if let notice = app.notice {
        NoticeBanner(notice: notice) { action in app.act(on: action) }
          .padding(.bottom, 72)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy, value: app.notice)
    .overlay {
      if app.loading.gate.blocks {
        LoadingCover(showLogo: app.loading.gate.phase == .shown)
      }
    }
    .environment(\.readingFont, app.readingFont)
    .onChange(of: app.gateBusy, initial: true) { app.updateGate() }
    .onChange(of: app.readingFont, initial: true) { applyLargeTitleFont(app.readingFont) }
    .onChange(of: scenePhase == .active && app.model.delayPending, initial: true) { _, prompt in
      if prompt {
        app.promptIfDelayed()
      }
    }
    .onChange(of: app.notice) {
      if let notice = app.notice {
        AccessibilityNotification.Announcement(notice.text).post()
      }
    }
    .task {
      WebViewPool.warm()
      app.start()
    }
  }
}

/// The loading screen: an opaque cover that takes every touch, so nothing half loaded shows or can
/// be tapped, with the broadcasting logo once `showLogo`.
private struct LoadingCover: View {
  let showLogo: Bool

  var body: some View {
    ZStack {
      Color.launchPage
      if showLogo {
        Logo(loading: true)
          .frame(width: 56, height: 56)
          .transition(.opacity)
      }
    }
    .ignoresSafeArea()
    .contentShape(.rect)
    .onTapGesture {}
    .gesture(DragGesture(minimumDistance: 0))
    .animation(.easeOut(duration: 0.2), value: showLogo)
    .accessibilityAddTraits(.isModal)
  }
}

/// Sets the navigation bars' large titles in the reading font, as the large page headings are.
@MainActor
private func applyLargeTitleFont(_ font: ReadingFont) {
  let descriptor = UIFontDescriptor(fontAttributes: [
    .family: font.familyName,
    .traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.bold],
  ])
  let title = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(
    for: UIFont(descriptor: descriptor, size: 34))
  UINavigationBar.appearance().largeTitleTextAttributes = [.font: title]
  // The appearance proxy reaches only bars made later, so the bars on show change by hand.
  let windows = UIApplication.shared.connectedScenes
    .compactMap { scene in scene as? UIWindowScene }
    .flatMap(\.windows)
  for window in windows {
    for bar in navigationBars(in: window) {
      bar.largeTitleTextAttributes = [.font: title]
    }
  }
}

@MainActor
private func navigationBars(in view: UIView) -> [UINavigationBar] {
  if let bar = view as? UINavigationBar {
    [bar]
  } else {
    view.subviews.flatMap(navigationBars(in:))
  }
}
