import Foundation
import Testing

@testable import ReaderCore

/// The repo's `shared/fixtures`, the cases web and Android pass too.
let sharedFixtures = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent()  // ReaderCoreTests
  .deletingLastPathComponent()  // Tests
  .deletingLastPathComponent()  // ReaderCore
  .deletingLastPathComponent()  // apple
  .deletingLastPathComponent()  // repo root
  .appendingPathComponent("shared/fixtures")

/// The repo's `shared/policy`, the policies as the apps show them.
let sharedPolicy = sharedFixtures.deletingLastPathComponent().appendingPathComponent("policy")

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
