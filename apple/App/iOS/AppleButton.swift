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

    func makeUIView(context: Context) -> ASAuthorizationAppleIDButton {
      let button = ASAuthorizationAppleIDButton(type: .continue, style: dark ? .white : .black)
      button.cornerRadius = ProviderButton.cornerRadius
      button.addTarget(
        context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
      return button
    }

    func updateUIView(_ button: ASAuthorizationAppleIDButton, context: Context) {
      context.coordinator.action = action
      button.isEnabled = context.environment.isEnabled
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
