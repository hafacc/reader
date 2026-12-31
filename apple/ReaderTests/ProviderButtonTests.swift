import AuthenticationServices
import ReaderSync
import SwiftUI
import Testing

@testable import Reader

@MainActor
struct ProviderButtonTests {
  private func appleButton(in view: UIView) -> UIView? {
    view is ASAuthorizationAppleIDButton
      ? view : view.subviews.lazy.compactMap(appleButton(in:)).first
  }

  @Test("every provider's button takes the same room", arguments: AccountProvider.allCases)
  func sameSize(_ provider: AccountProvider) {
    let host = UIHostingController(rootView: ProviderButton(provider: provider) {})
    #expect(host.sizeThatFits(in: CGSize(width: 400, height: 400)) == ProviderButton.size)
  }

  @Test("Apple's button takes touches just outside what it draws")
  func appleTouches() throws {
    let host = UIHostingController(
      rootView: ProviderButton(provider: .apple) {}.padding(20).ignoresSafeArea())
    let scene = try #require(
      UIApplication.shared.connectedScenes.lazy.compactMap { scene in scene as? UIWindowScene }
        .first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 236, height: 76)
    window.rootViewController = host
    window.isHidden = false
    window.layoutIfNeeded()
    let button = try #require(appleButton(in: window))
    let drawn = button.convert(button.bounds, to: window)
    #expect(drawn.size == ProviderButton.size)
    for vertical in [drawn.minY - 3, drawn.midY, drawn.maxY + 3] {
      #expect(window.hitTest(CGPoint(x: drawn.midX, y: vertical), with: nil) === button)
    }
    #expect(window.hitTest(CGPoint(x: drawn.midX, y: drawn.maxY + 6), with: nil) !== button)
  }
}
