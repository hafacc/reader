import Foundation
import Testing

@testable import ReaderCore

/// The repo's `shared/fixtures`, the cases web and Android pass too, copied into the test bundle.
let sharedFixtures = Bundle.module.resourceURL!.appendingPathComponent("fixtures")

/// The repo's `shared/policy`, the policies as the apps show them, copied into the test bundle.
let sharedPolicy = Bundle.module.resourceURL!.appendingPathComponent("policy")

/// The raw bytes of `shared/fixtures/<name>`.
func fixtureData(_ name: String) throws -> Data {
  try Data(contentsOf: sharedFixtures.appendingPathComponent(name))
}

/// `shared/fixtures/<name>` as text.
func fixtureText(_ name: String) throws -> String {
  try String(decoding: fixtureData(name), as: UTF8.self)
}

/// `shared/fixtures/<name>` as parsed JSON.
func fixtureJSON(_ name: String) throws -> Any {
  try JSONSerialization.jsonObject(with: fixtureData(name), options: [.fragmentsAllowed])
}
