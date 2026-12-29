import AuthenticationServices
import Testing

@testable import Reader

@MainActor
@Test func appleGetsOnlyTheNoncesHash() {
  // the SHA-256 of "abc", from FIPS 180-2
  let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
  let request = AppleSignIn.request(nonce: "abc", asksForProfile: true)
  #expect(request.nonce == hash)
  #expect(request.requestedScopes == [.fullName, .email])
}

@MainActor
@Test func confirmingADeletionAsksAppleForNoProfile() {
  #expect(AppleSignIn.request(nonce: "abc", asksForProfile: false).requestedScopes == [])
}

@MainActor
@Test func everySignInHasItsOwnNonce() {
  #expect(GoogleSignIn.randomToken(byteCount: 32) != GoogleSignIn.randomToken(byteCount: 32))
}
