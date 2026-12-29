import AuthenticationServices
import UIKit

/// The window to show a sign-in sheet over: the key window, else any window of a connected scene,
/// else a new window in the first scene; nil with no scene.
@MainActor
func signInWindow() -> ASPresentationAnchor? {
  let scenes = UIApplication.shared.connectedScenes.compactMap { scene in scene as? UIWindowScene }
  let windows = scenes.flatMap(\.windows)
  if let window = windows.first(where: \.isKeyWindow) ?? windows.first {
    return window
  } else {
    return scenes.first.map { scene in ASPresentationAnchor(windowScene: scene) }
  }
}
