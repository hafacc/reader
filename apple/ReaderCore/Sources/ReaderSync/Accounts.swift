import Foundation

/// A way to sign in to an account.
public enum AccountProvider: String, Sendable, CaseIterable {
  /// An Apple Account.
  case apple = "apple.com"

  /// A Google account.
  case google = "google.com"
}

/// The sign-ins connected to an account, from Firebase's provider ids; ids of anything else are
/// ignored.
public func connectedProviders(_ ids: some Sequence<String>) -> Set<AccountProvider> {
  Set(ids.compactMap(AccountProvider.init(rawValue:)))
}

/// The sign-in that confirms deleting an account: Apple whenever it is connected, since only a
/// fresh Apple sign-in gives the code to revoke it with, else Google.
public func confirmingProvider(_ connected: Set<AccountProvider>) -> AccountProvider {
  connected.contains(.apple) ? .apple : .google
}

// Domains of the random addresses Apple makes for people who hide theirs.
private let hiddenEmailDomains = ["@privaterelay.appleid.com", "@private.icloud.com"]

/// The letter on an account's badge: its email's first, or its name's when Apple hides the email
/// or gives none; empty when there is neither.
public func accountInitial(email: String, name: String) -> String {
  let hidden = hiddenEmailDomains.contains { domain in email.lowercased().hasSuffix(domain) }
  let address = email.trimmingCharacters(in: .whitespaces)
  let source = hidden || address.isEmpty ? name.trimmingCharacters(in: .whitespaces) : address
  return source.prefix(1).uppercased()
}
