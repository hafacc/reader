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
    .syncQuestions()
    .overlay(alignment: .bottom) {
      if let notice = app.notice {
        NoticeBanner(notice: notice) { action in app.act(on: action) }
          .padding(.bottom, 72)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy, value: app.notice)
    .overlay {
      if app.covered {
        LoadingCover(
          opening: app.model.state.letIns == 0, turning: app.loading.gate.phase == .shown
        )
        .transition(.opacity)
      }
    }
    .animation(.easeOut(duration: 0.15), value: app.covered)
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

extension View {
  /// Asks sync's questions over whatever screen is on show, since each has to be answered before
  /// signing in or out goes on. The answers change what is asked, so dismissing changes nothing.
  fileprivate func syncQuestions() -> some View {
    modifier(SyncQuestions())
  }
}

/// What to do with this device's feeds when signing in, and with unsent changes when signing out.
private struct SyncQuestions: ViewModifier {
  @Environment(AppModel.self) private var app
  // keeps the number on show while the answered question goes away
  @State private var lastMissing = 1

  func body(content: Content) -> some View {
    content
      .alert(
        Copy.syncMissingFeeds(app.syncUi.missingFeeds ?? lastMissing),
        isPresented: Binding(get: { app.asksAboutFeeds }, set: { _ in })
      ) {
        Button(Copy.syncAddLocal) { app.addLocal() }
          .keyboardShortcut(.defaultAction)
        Button(Copy.syncRemoveLocal, role: .destructive) { app.replaceLocal() }
        Button(Copy.syncCancelSignIn, role: .cancel) { app.syncEngine?.cancelSignIn() }
      }
      .alert(
        Copy.syncUnsent, isPresented: Binding(get: { app.asksAboutUnsent }, set: { _ in })
      ) {
        Button(Copy.syncStay, role: .cancel) { app.syncEngine?.staySignedIn() }
        Button(Copy.syncSignOutAnyway, role: .destructive) { app.syncEngine?.signOutAnyway() }
      } message: {
        Text(Copy.syncUnsentLoses)
      }
      .onChange(of: app.syncUi.missingFeeds, initial: true) { _, missing in
        lastMissing = missing ?? lastMissing
      }
  }
}

/// The loading screen: an opaque cover that takes every touch, so nothing half loaded shows or can
/// be tapped. The one shown as the app opens takes over from the launch screen with the same still
/// logo; any other starts blank. The logo broadcasts once the load is slow, and goes on while the
/// cover fades.
private struct LoadingCover: View {
  let turning: Bool
  @State private var opening: Bool
  @State private var turned: Bool

  /// A cover shown as the app opens when `opening`, its logo broadcasting once `turning`.
  init(opening: Bool, turning: Bool) {
    self.turning = turning
    _opening = State(initialValue: opening)
    _turned = State(initialValue: turning)
  }

  var body: some View {
    ZStack {
      Color.launchPage
      if opening || turned {
        // The launch screen's LaunchLogo is this size.
        Logo(loading: turned)
          .frame(width: 56, height: 56)
          .transition(.opacity)
      }
    }
    .ignoresSafeArea()
    .contentShape(.rect)
    .onTapGesture {}
    .gesture(DragGesture(minimumDistance: 0))
    .onChange(of: turning) { turned = turned || turning }
    .animation(.easeOut(duration: 0.2), value: turned)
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
