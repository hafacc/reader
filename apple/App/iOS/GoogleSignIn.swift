import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// Why Google sign-in gave no tokens.
enum GoogleSignInError: Error, Equatable {
  /// The person closed Google's page or declined.
  case canceled
  /// Google's redirect or token answer didn't carry what was asked for.
  case invalidAnswer(String)
  /// The app had no window to show Google's page over.
  case noWindow
  /// The system would not show Google's page.
  case notStarted
}

/// The tokens Firebase needs to sign in with Google.
struct GoogleTokens: Sendable, Equatable {
  /// The OpenID id token, issued to the iOS client.
  var idToken: String
  /// The OAuth access token.
  var accessToken: String
}

/// Google sign-in without Google's SDK: the authorization code flow with PKCE against the iOS
/// client, in the system's sign-in sheet, ending at the reversed client id Google sends iOS
/// clients back to. It asks only for the person's identity; Firebase keeps the session after.
@MainActor
final class GoogleSignIn {
  private static let authorizationEndpoint = URL(
    string: "https://accounts.google.com/o/oauth2/v2/auth")!
  private static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!

  private let clientID: String
  private let session: URLSession

  /// Sign-in with the iOS OAuth client `clientID`.
  init(clientID: String = SyncConfig.iOSClientID, session: URLSession = .shared) {
    self.clientID = clientID
    self.session = session
  }

  /// The reversed client id, the scheme Google redirects back to.
  var redirectScheme: String {
    "com.googleusercontent.apps."
      + clientID.replacingOccurrences(of: ".apps.googleusercontent.com", with: "")
  }

  private var redirectURI: String { "\(redirectScheme):/oauthredirect" }

  /// Show Google's sign-in page and return its tokens.
  func signIn() async throws -> GoogleTokens {
    let verifier = Self.randomToken(byteCount: 32)
    let state = Self.randomToken(byteCount: 16)
    let callback = try await authorize(
      url: authorizationURL(challenge: Self.challenge(verifier), state: state))
    let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let answer = { (name: String) in items.first { item in item.name == name }?.value }
    if let error = answer("error") {
      throw error == "access_denied"
        ? GoogleSignInError.canceled : GoogleSignInError.invalidAnswer(error)
    }
    guard answer("state") == state, let code = answer("code") else {
      throw GoogleSignInError.invalidAnswer("no code")
    }
    return try await exchange(code: code, verifier: verifier)
  }

  /// The window to show the sign-in sheet over: the key window, else any window of a connected
  /// scene, else a new window in the first scene.
  private static func findAnchor() -> ASPresentationAnchor? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { scene in scene as? UIWindowScene
    }
    let windows = scenes.flatMap(\.windows)
    if let window = windows.first(where: \.isKeyWindow) ?? windows.first {
      return window
    } else {
      return scenes.first.map { scene in ASPresentationAnchor(windowScene: scene) }
    }
  }

  private func authorizationURL(challenge: String, state: String) -> URL {
    var components = URLComponents(
      url: Self.authorizationEndpoint, resolvingAgainstBaseURL: false)!
    components.queryItems = [
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "scope", value: "openid email profile"),
      URLQueryItem(name: "code_challenge", value: challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256"),
      URLQueryItem(name: "state", value: state),
      // signing out leaves Google's grant in place, so always offer the choice of account
      URLQueryItem(name: "prompt", value: "select_account"),
    ]
    return components.url!
  }

  private func authorize(url: URL) async throws -> URL {
    guard let anchor = Self.findAnchor() else {
      throw GoogleSignInError.noWindow
    }
    let presenter = Presenter(anchor: anchor)
    return try await withCheckedThrowingContinuation { continuation in
      let session = ASWebAuthenticationSession(
        url: url, callback: .customScheme(redirectScheme)
      ) { callback, error in
        // the session holds its presenter weakly, and nothing else holds the session; the
        // presenter keeps the session, and this closure the presenter, until it runs
        presenter.session = nil
        if let callback {
          continuation.resume(returning: callback)
        } else if let error = error as? ASWebAuthenticationSessionError,
          error.code == .canceledLogin
        {
          continuation.resume(throwing: GoogleSignInError.canceled)
        } else {
          continuation.resume(
            throwing: error ?? GoogleSignInError.invalidAnswer("no callback"))
        }
      }
      session.presentationContextProvider = presenter
      presenter.session = session
      // a session that does not start never calls back
      if !session.start() {
        presenter.session = nil
        continuation.resume(throwing: GoogleSignInError.notStarted)
      }
    }
  }

  /// Shows the sign-in sheet over a window found before it starts.
  private final class Presenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: ASPresentationAnchor
    /// The session it presents, held until the session calls back.
    var session: ASWebAuthenticationSession?

    init(anchor: ASPresentationAnchor) {
      self.anchor = anchor
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
      anchor
    }
  }

  private struct TokenAnswer: Decodable {
    var accessToken: String
    var idToken: String?

    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case idToken = "id_token"
    }
  }

  private func exchange(code: String, verifier: String) async throws -> GoogleTokens {
    var request = URLRequest(url: Self.tokenEndpoint)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    var form = URLComponents()
    form.queryItems = [
      URLQueryItem(name: "client_id", value: clientID),
      URLQueryItem(name: "code", value: code),
      URLQueryItem(name: "code_verifier", value: verifier),
      URLQueryItem(name: "grant_type", value: "authorization_code"),
      URLQueryItem(name: "redirect_uri", value: redirectURI),
    ]
    request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
    let (body, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw GoogleSignInError.invalidAnswer("token request failed")
    }
    let answer = try JSONDecoder().decode(TokenAnswer.self, from: body)
    guard let idToken = answer.idToken else {
      throw GoogleSignInError.invalidAnswer("no id token")
    }
    return GoogleTokens(idToken: idToken, accessToken: answer.accessToken)
  }

  private static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func randomToken(byteCount: Int) -> String {
    var generator = SystemRandomNumberGenerator()
    return base64URL(
      Data((0..<byteCount).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
  }

  /// The S256 PKCE challenge for a verifier.
  static func challenge(_ verifier: String) -> String {
    base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
  }
}
