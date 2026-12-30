import AuthenticationServices
import SwiftUI

/// The system's own "Continue with Apple" button: black on light, white on dark.
struct AppleButton: View {
  /// What a tap does.
  let action: () -> Void

  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    // the button's colors are fixed once it is made, so each scheme gets its own
    SystemButton(dark: colorScheme == .dark, action: action)
      .id(colorScheme)
  }

  private struct SystemButton: UIViewRepresentable {
    let dark: Bool
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
      Coordinator(action: action)
    }

    func makeUIView(context: Context) -> UIView {
      let button = TallTouchButton(type: .continue, style: dark ? .white : .black)
      button.cornerRadius = ProviderButton.cornerRadius
      button.addTarget(
        context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
      let area = UIView()
      area.addSubview(button)
      button.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: area.leadingAnchor),
        button.trailingAnchor.constraint(equalTo: area.trailingAnchor),
        button.centerYAnchor.constraint(equalTo: area.centerYAnchor),
        button.heightAnchor.constraint(equalToConstant: ProviderButton.size.height),
      ])
      return area
    }

    func updateUIView(_ area: UIView, context: Context) {
      context.coordinator.action = action
      for case let button as UIControl in area.subviews {
        button.isEnabled = context.environment.isEnabled
      }
    }
  }

  /// The system's button, also taking touches just above and below what it draws.
  private final class TallTouchButton: ASAuthorizationAppleIDButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      let extra = (ProviderButton.touchHeight - bounds.height) / 2
      return bounds.insetBy(dx: 0, dy: -extra).contains(point)
    }
  }

  @MainActor
  private final class Coordinator: NSObject {
    var action: () -> Void

    init(action: @escaping () -> Void) {
      self.action = action
    }

    @objc func tapped() {
      action()
    }
  }
}
