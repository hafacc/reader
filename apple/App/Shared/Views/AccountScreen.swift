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

/// Sign-in and sync: signed out, waiting for the account choice, or signed in; with links to the
/// privacy policy, terms, contact, feedback and the source code.
struct AccountScreen: View {
  @Environment(AppModel.self) private var app
  @State private var confirmingDelete = false
  @State private var confirmTask: Task<Void, Never>?

  var body: some View {
    let sync = app.syncUi
    let report = sync.report
    Form {
      if report.status == .waiting {
        Section {
          LabeledContent(Copy.syncSignedInAs, value: report.email)
          Text(Copy.syncSwitchBody)
            .font(.subheadline)
          Button(Copy.syncSwitchReplace) { app.replaceLocal() }
          Button(Copy.syncSwitchCancel, role: .cancel) { app.syncEngine?.signOut() }
        }
      } else if !report.email.isEmpty {
        signedIn(sync)
      } else {
        Section {
          Button {
            app.signIn()
          } label: {
            Label(Copy.syncSignIn, systemImage: "person.crop.circle")
          }
          .disabled(!app.signInAvailable || report.status == .connecting)
          if sync.signInFailed {
            Text(Copy.syncSignInFailed)
              .foregroundStyle(.red)
          }
        } footer: {
          Text(app.signInAvailable ? Copy.syncExplain : Copy.syncUnavailable)
        }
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
  }

  @ViewBuilder
  private func signedIn(_ sync: SyncUi) -> some View {
    let report = sync.report
    Section {
      HStack(spacing: 14) {
        AccountAvatar(
          email: report.email, photoUrl: report.photoUrl, status: report.status, size: 44)
        VStack(alignment: .leading, spacing: 2) {
          Text(Copy.syncSignedInAs)
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Text(report.email)
            .lineLimit(1)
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
      Button(Copy.syncSignOut) { app.syncEngine?.signOut() }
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
      .disabled(sync.deleting)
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

  private func linked(_ markdown: String) -> AttributedString {
    (try? AttributedString(markdown: markdown)) ?? AttributedString(markdown)
  }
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
