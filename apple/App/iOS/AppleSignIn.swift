import AuthenticationServices
import CryptoKit
import Foundation

/// Why Sign in with Apple gave no token.
enum AppleSignInError: Error, Equatable {
  /// The person closed Apple's sheet.
  case canceled
  /// Apple's answer didn't carry what was asked for.
  case invalidAnswer(String)
  /// The app had no window to show Apple's sheet over.
  case noWindow
}

/// What Firebase needs from a sign-in with Apple.
struct AppleTokens: Sendable, Equatable {
  /// The identity token, holding the hash of ``nonce``.
  var idToken: String
  /// The random text made for this sign-in, which shows Firebase the token was made for it.
  var nonce: String
  /// The person's name, which Apple gives only the first time.
  var fullName: PersonNameComponents?
  /// The one-time code, good for five minutes, that Firebase revokes the app's access with.
  var authorizationCode: String?
}

/// Sign in with Apple in the system's own sheet.
@MainActor
final class AppleSignIn {
  // The sheet on show, which the system holds only weakly.
  private var showing: Sheet?

  /// Show Apple's sheet and return its tokens, asking for the person's name and email address only
  /// when `asksForProfile`.
  func signIn(asksForProfile: Bool) async throws -> AppleTokens {
    guard let window = signInWindow() else {
      throw AppleSignInError.noWindow
    }
    guard showing == nil else {
      throw AppleSignInError.canceled
    }
    let nonce = GoogleSignIn.randomToken(byteCount: 32)
    let sheet = Sheet(request: Self.request(nonce: nonce, asksForProfile: asksForProfile), window)
    showing = sheet
    defer { showing = nil }
    let credential = try await sheet.credential()
    guard
      let token = credential.identityToken.map({ data in String(decoding: data, as: UTF8.self) })
    else {
      throw AppleSignInError.invalidAnswer("no identity token")
    }
    return AppleTokens(
      idToken: token, nonce: nonce, fullName: credential.fullName,
      authorizationCode: credential.authorizationCode.map { data in
        String(decoding: data, as: UTF8.self)
      })
  }

  /// The request for a sign-in with `nonce`, which Apple gets only the hash of.
  static func request(nonce: String, asksForProfile: Bool) -> ASAuthorizationAppleIDRequest {
    let request = ASAuthorizationAppleIDProvider().createRequest()
    request.requestedScopes = asksForProfile ? [.fullName, .email] : []
    request.nonce = hash(nonce)
    return request
  }

  /// The SHA-256 of `nonce` in lower-case hexadecimal, as Firebase checks it.
  static func hash(_ nonce: String) -> String {
    SHA256.hash(data: Data(nonce.utf8)).map { byte in String(format: "%02x", byte) }.joined()
  }

  /// One showing of Apple's sheet.
  private final class Sheet: NSObject, ASAuthorizationControllerDelegate,
    ASAuthorizationControllerPresentationContextProviding
  {
    private let controller: ASAuthorizationController
    private let window: ASPresentationAnchor
    private var continuation: CheckedContinuation<ASAuthorizationAppleIDCredential, any Error>?

    init(request: ASAuthorizationAppleIDRequest, _ window: ASPresentationAnchor) {
      controller = ASAuthorizationController(authorizationRequests: [request])
      self.window = window
    }

    func credential() async throws -> ASAuthorizationAppleIDCredential {
      controller.delegate = self
      controller.presentationContextProvider = self
      return try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        controller.performRequests()
      }
    }

    private func finish(_ result: Result<ASAuthorizationAppleIDCredential, any Error>) {
      continuation?.resume(with: result)
      continuation = nil
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
      window
    }

    func authorizationController(
      controller: ASAuthorizationController,
      didCompleteWithAuthorization authorization: ASAuthorization
    ) {
      if let credential = authorization.credential as? ASAuthorizationAppleIDCredential {
        finish(.success(credential))
      } else {
        finish(.failure(AppleSignInError.invalidAnswer("another kind of credential")))
      }
    }

    func authorizationController(
      controller: ASAuthorizationController, didCompleteWithError error: any Error
    ) {
      if (error as? ASAuthorizationError)?.code == .canceled {
        finish(.failure(AppleSignInError.canceled))
      } else {
        finish(.failure(error))
      }
    }
  }
}
