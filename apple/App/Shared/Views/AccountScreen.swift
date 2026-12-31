import ReaderCore
import ReaderState
import ReaderSync
import SwiftUI

/// The retention choices, as days; nil keeps synced articles forever.
private let retentionChoices: [RetentionDays] = [30, 90, 365, nil]

private func retentionLabel(_ days: RetentionDays) -> String {
  switch days {
  case 30: Copy.retention30
  case 90: Copy.retention90
  case 365: Copy.retention365
  default: Copy.retentionForever
  }
}

/// Sign-in and sync: signed out, signing in on a device with feeds, or signed in; with links to the
/// privacy policy, terms, contact, feedback and the source code.
struct AccountScreen: View {
  @Environment(AppModel.self) private var app
  @State private var confirmingDelete = false
  @State private var confirmTask: Task<Void, Never>?

  var body: some View {
    let sync = app.syncUi
    let report = sync.report
    Form {
      if sync.joining {
        joining(report)
      } else if report.signedIn {
        signedIn(sync)
      } else {
        signedOut(sync)
      }
      Section {
        NavigationLink(Copy.privacy, value: Route.privacy)
        NavigationLink(Copy.terms, value: Route.terms)
        NavigationLink(Copy.contact, value: Route.contact)
        Button(Copy.feedback) { app.open(SyncConfig.feedbackURL) }
          .tint(.primary)
        Button(Copy.source) { app.open(SyncConfig.sourceURL) }
          .tint(.primary)
      }
    }
    .navigationTitle(Copy.syncHeading)
    .navigationBarTitleDisplayMode(.large)
    .onAppear { app.syncEngine?.refreshAccount() }
  }

  /// What names the account; empty when Apple gave neither an email address nor a name.
  private func shownAs(_ report: SyncReport) -> String {
    report.email.isEmpty ? report.name : report.email
  }

  @ViewBuilder
  private func signedOut(_ sync: SyncUi) -> some View {
    Section {
      if let problem = signedOutProblem(sync) {
        Text(problem)
          .foregroundStyle(.red)
      }
      ForEach(AccountProvider.allCases, id: \.self) { provider in
        LabeledContent(providerName(provider)) {
          ProviderButton(provider: provider) { app.signIn(with: provider) }
        }
      }
      .disabled(!app.signInAvailable || sync.report.status == .connecting)
    } footer: {
      Text(app.signInAvailable ? Copy.syncExplain : Copy.syncUnavailable)
    }
  }

  private func providerName(_ provider: AccountProvider) -> String {
    switch provider {
    case .google: Copy.syncGoogle
    case .apple: Copy.syncApple
    }
  }

  private func signedOutProblem(_ sync: SyncUi) -> String? {
    switch sync.signInProblem {
    case .failed: Copy.syncSignInFailed
    case .emailInUse: Copy.syncEmailInUse
    case nil:
      if sync.deleteFailed {
        Copy.syncDeleteUnfinished
      } else {
        sync.appleStillListed ? Copy.syncAppleStillListed : nil
      }
    }
  }

  /// Which sign-ins open the account, with a button to connect the missing one.
  private func signIns(_ sync: SyncUi) -> some View {
    Section {
      ForEach(AccountProvider.allCases, id: \.self) { provider in
        if sync.report.providers.contains(provider) {
          LabeledContent(providerName(provider), value: Copy.syncConnected)
        } else {
          LabeledContent(providerName(provider)) {
            ProviderButton(provider: provider) { app.syncEngine?.connect(provider) }
              .disabled(sync.connecting || sync.deleting || sync.signingOut)
          }
        }
      }
      switch sync.connectProblem {
      case .failed: connectProblem(AttributedString(Copy.syncConnectFailed))
      case .inUse:
        connectProblem(
          inUse(
            sync.report.providers.contains(.google) ? Copy.syncAppleInUse : Copy.syncGoogleInUse))
      case .emailInUse: connectProblem(inUse(Copy.syncEmailTaken))
      case nil: EmptyView()
      }
    } header: {
      Text(Copy.syncSignIns)
    } footer: {
      Text(Copy.syncSignInsNote)
    }
  }

  /// `problem`, that a sign-in belongs to another account, with a link to the page that deletes that
  /// one without touching this device.
  private func inUse(_ problem: String) -> AttributedString {
    linked(
      "\(problem) [\(Copy.deletePageLink)](\(SyncConfig.siteURL)/delete) \(Copy.syncInUseSteps)")
  }

  private func connectProblem(_ text: AttributedString) -> some View {
    Text(text)
      .font(.subheadline)
      .foregroundStyle(.red)
  }

  /// Who is signed in and how sync is doing.
  private func account(_ report: SyncReport) -> some View {
    Section {
      HStack(spacing: 14) {
        AccountAvatar(report: report, size: 44)
        if shownAs(report).isEmpty {
          Text(Copy.syncSignedInApple)
        } else {
          VStack(alignment: .leading, spacing: 2) {
            Text(Copy.syncSignedInAs)
              .font(.subheadline)
              .foregroundStyle(.secondary)
            Text(shownAs(report))
              .lineLimit(1)
              // a hidden address is long, and people need all of it
              .minimumScaleFactor(0.6)
          }
        }
      }
      .accessibilityElement(children: .combine)
      Label {
        Text(syncStatusText(report.status))
      } icon: {
        Image(systemName: syncStatusSymbol(report.status))
          .foregroundStyle(syncStatusColor(report.status))
      }
      if report.loadingOlder {
        Text(Copy.syncLoadingOlder)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }

  /// Signed in, before this device's feeds and the account's come together; the question itself is
  /// an alert.
  @ViewBuilder
  private func joining(_ report: SyncReport) -> some View {
    account(report)
    Section {
      Button(Copy.syncCancelSignIn) { app.syncEngine?.cancelSignIn() }
    }
  }

  @ViewBuilder
  private func signedIn(_ sync: SyncUi) -> some View {
    let report = sync.report
    account(report)
    signIns(sync)
    Section {
      Picker(
        Copy.retentionLabel,
        selection: Binding(
          get: { report.retention }, set: { days in app.syncEngine?.setRetention(days) })
      ) {
        ForEach(retentionChoices, id: \.self) { days in
          Text(retentionLabel(days)).tag(days)
        }
      }
    } footer: {
      Text(Copy.retentionNote)
    }
    Section {
      Button {
        app.syncEngine?.signOut()
      } label: {
        HStack {
          Text(Copy.syncSignOut)
          if sync.signingOut {
            Spacer()
            ProgressView()
          }
        }
      }
      .disabled(sync.signingOut || sync.deleting)
    } footer: {
      Text(Copy.syncSignOutNote)
    }
    Section {
      Button(role: .destructive) {
        if confirmingDelete {
          confirmingDelete = false
          app.syncEngine?.deleteAccount()
        } else {
          confirmingDelete = true
          confirmTask?.cancel()
          confirmTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled {
              confirmingDelete = false
            }
          }
        }
      } label: {
        Text(
          sync.deleting
            ? Copy.syncDeleting : confirmingDelete ? Copy.syncDeleteConfirm : Copy.syncDeleteAccount
        )
        .fontWeight(confirmingDelete ? .semibold : .regular)
      }
      .disabled(sync.deleting || sync.signingOut)
      .sensoryFeedback(.warning, trigger: confirmingDelete) { _, now in now }
      if sync.deleteFailed {
        Text(Copy.syncDeleteFailed)
          .foregroundStyle(.red)
      }
    } footer: {
      Text(Copy.syncDeleteHint)
    }
  }
}

/// How to reach support: the email address, which a tap writes to, with a menu to copy it;
/// feedback on GitHub; and where to delete the account and read the privacy policy.
struct ContactScreen: View {
  @Environment(AppModel.self) private var app

  var body: some View {
    let site = SyncConfig.siteURL.absoluteString
    Form {
      Section {
        Text(Copy.contactBody)
        Link(
          SyncConfig.supportEmail, destination: URL(string: "mailto:\(SyncConfig.supportEmail)")!
        )
        .contextMenu {
          Button(Copy.contactCopy, systemImage: "doc.on.doc") {
            UIPasteboard.general.string = SyncConfig.supportEmail
          }
        }
      }
      Section {
        Text(
          linked(
            "\(Copy.contactFeedback) [\(Copy.contactFeedbackLink)](\(SyncConfig.feedbackURL)).")
        )
        Text(linked("\(Copy.contactSource) [\(Copy.contactSourceLink)](\(SyncConfig.sourceURL))."))
        Text(
          linked(
            "\(Copy.contactDelete) [\(Copy.contactDeleteLink)](\(site)/delete). \(Copy.contactPrivacy) [\(Copy.contactPrivacyLink)](\(site)/privacy)."
          ))
      }
    }
    .environment(
      \.openURL,
      OpenURLAction { url in
        app.openInfoLink(url)
        return .handled
      }
    )
    .navigationTitle(Copy.contactUs)
    .toolbar {
      ToolbarItem(placement: .bottomBar) {
        Button(Copy.openOnWeb) {
          app.open(SyncConfig.siteURL.appending(path: "contact"))
        }
      }
    }
  }
}

private func linked(_ markdown: String) -> AttributedString {
  (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
}

/// Which policy a ``PolicyScreen`` shows.
enum Policy {
  /// The privacy policy.
  case privacy
  /// The terms of service.
  case terms

  /// The page's name, in the bundle and on the web.
  var name: String {
    switch self {
    case .privacy: "privacy"
    case .terms: "terms"
    }
  }

  /// The page's title.
  var title: String {
    switch self {
    case .privacy: Copy.privacyTitle
    case .terms: Copy.termsTitle
    }
  }
}

/// The privacy policy or the terms, from the same text as their web pages, with a button that
/// opens the web page.
struct PolicyScreen: View {
  @Environment(AppModel.self) private var app
  @Environment(\.readingFont) private var readingFont
  /// The page.
  let policy: Policy

  var body: some View {
    let source =
      Bundle.main.url(forResource: policy.name, withExtension: "html")
      .flatMap { url in try? String(contentsOf: url, encoding: .utf8) } ?? ""
    HTMLView(html: policyDocument(source, font: readingFont)) { url in
      app.openInfoLink(url)
    }
    .ignoresSafeArea(edges: .bottom)
    .navigationTitle(policy.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .bottomBar) {
        Button(Copy.openOnWeb) {
          app.open(SyncConfig.siteURL.appending(path: policy.name))
        }
      }
    }
  }
}
