import Testing

@testable import ReaderSync

struct AccountsTests {
  @Test("only Google and Apple count as connected")
  func connected() {
    #expect(connectedProviders(["apple.com", "firebase", "google.com"]) == [.google, .apple])
    #expect(connectedProviders(["firebase", "password"]).isEmpty)
  }

  @Test("Apple confirms a deletion whenever it is connected")
  func confirming() {
    #expect(confirmingProvider([.google, .apple]) == .apple)
    #expect(confirmingProvider([.apple]) == .apple)
    #expect(confirmingProvider([.google]) == .google)
  }

  @Test("the badge's letter comes from the email, or the name when it is hidden or missing")
  func initial() {
    #expect(accountInitial(email: "reader@example.com", name: "Sam") == "R")
    #expect(accountInitial(email: "x7k2@privaterelay.appleid.com", name: "sam") == "S")
    #expect(accountInitial(email: "", name: " Sam") == "S")
    #expect(accountInitial(email: "x7k2@privaterelay.appleid.com", name: "") == "")
    #expect(accountInitial(email: "", name: "") == "")
  }
}
