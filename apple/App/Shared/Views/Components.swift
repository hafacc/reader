import ReaderCore
import ReaderSync
import SwiftUI

/// A small picture from `source`, or the first letter of `title` on a tile when there is none or it
/// fails.
struct SiteIcon: View {
  /// The picture's address; empty for none.
  let source: String
  /// The name whose first letter stands in.
  let title: String
  /// The side of the square, scaled with Dynamic Type.
  var size: CGFloat = 20
  /// Called when the picture fails to load.
  var onFail: () -> Void = {}

  @ScaledMetric private var scale: CGFloat = 1

  var body: some View {
    let side = size * scale
    RemoteImage(
      address: source, fits: true, placeholder: { letterTile(side: side) }, onFail: onFail
    )
    .frame(width: side, height: side)
    .background(Color(.tertiarySystemFill))
    .clipShape(RoundedRectangle(cornerRadius: side * 0.25, style: .continuous))
    .accessibilityHidden(true)
  }

  private func letterTile(side: CGFloat) -> some View {
    RoundedRectangle(cornerRadius: side * 0.25, style: .continuous)
      .fill(Color(.tertiarySystemFill))
      .overlay {
        Text(title.prefix(1).uppercased())
          .font(.system(size: side * 0.55, weight: .semibold))
          .foregroundStyle(.secondary)
      }
  }
}

/// A feed's picture: its own icon, else the site's favicon, else its first letter on a tile.
struct FeedIcon: View {
  /// The feed.
  let feed: Feed
  /// The side of the square.
  var size: CGFloat = 20
  /// Called when the picture fails to load, so the feed's own icon can be looked for.
  var onFail: () -> Void = {}

  var body: some View {
    SiteIcon(
      source: feed.icon.isEmpty
        ? faviconFor(feed.siteUrl.isEmpty ? feed.url : feed.siteUrl) : feed.icon,
      title: feed.title, size: size, onFail: onFail)
  }
}

/// Signs in with one provider, in its own colors and with its own logo; the two are the same size.
struct ProviderButton: View {
  /// The corner radius of every provider's button.
  static let cornerRadius: CGFloat = 12

  /// Whose sign-in it opens.
  let provider: AccountProvider
  /// What a tap does.
  let action: () -> Void

  @Environment(\.isEnabled) private var isEnabled

  var body: some View {
    Group {
      switch provider {
      case .apple:
        AppleButton(action: action)
      case .google:
        Button(action: action) {
          HStack(spacing: 7) {
            Image("GoogleMark")
              .resizable()
              .frame(width: 17, height: 17)
              .accessibilityHidden(true)
            Text(Copy.syncContinueGoogle)
              .font(.system(size: 17, weight: .medium))
              .lineLimit(1)
              .minimumScaleFactor(0.6)
          }
          .foregroundStyle(Color.primary)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(
            Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: Self.cornerRadius)
          )
          .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius).strokeBorder(Color(.separator))
          }
          .contentShape(.rect)
        }
        .buttonStyle(.plain)
      }
    }
    .frame(height: 44)
    .opacity(isEnabled ? 1 : 0.6)
  }
}

/// The signed-in account as a round badge: its photo over its letter, or a person when it has
/// neither, which shows while the photo loads, when there is none or when it fails; with a dot for
/// the sync status, pulsing while at work.
struct AccountAvatar: View {
  /// The signed-in account.
  let report: SyncReport
  /// The badge's side.
  var size: CGFloat = 28

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    let status = report.status
    let pulsing = !reduceMotion && (status == .syncing || status == .connecting)
    let initial = accountInitial(email: report.email, name: report.name)
    ZStack {
      Circle().fill(Color.accentColor)
      Group {
        if initial.isEmpty {
          Image(systemName: "person.fill")
        } else {
          Text(initial)
        }
      }
      .font(.system(size: size / 2, weight: .semibold))
      .foregroundStyle(.white)
      RemoteImage(
        address: avatarPhotoAddress(report.photoUrl, sizePx: Int(size * displayScale)),
        placeholder: { Color.clear })
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
    .overlay(alignment: .bottomTrailing) {
      Circle()
        .fill(syncStatusColor(status))
        .frame(width: size * 0.36, height: size * 0.36)
        .padding(1.5)
        .background(Circle().fill(Color(.systemBackground)))
        .offset(x: 2, y: 2)
        .phaseAnimator([1.0, 0.45], trigger: pulsing) { dot, opacity in
          dot.opacity(pulsing ? opacity : 1)
        } animation: { _ in
          .easeInOut(duration: 0.7)
        }
    }
    .accessibilityHidden(true)
  }
}

/// A notice shown at the bottom of a screen for a moment, as a snackbar is on Android.
struct NoticeBanner: View {
  /// The notice.
  let notice: Notice
  /// Called when its button is pressed.
  let onAction: (NoticeAction) -> Void

  var body: some View {
    HStack(spacing: 12) {
      Text(notice.text)
        .accessibilityAddTraits(.isStaticText)
      if let action = notice.action {
        Button(Copy.openSettings) { onAction(action) }
          .fontWeight(.semibold)
      }
    }
    .font(.subheadline)
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .glassEffect(.regular, in: .capsule)
    .padding(.horizontal, 24)
  }
}
