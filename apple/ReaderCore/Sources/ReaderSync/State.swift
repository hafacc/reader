import Foundation

/// What sync remembers on this device for one account.
public struct SyncState: Sendable, Equatable {
  /// Newest server write time the entry listener has seen, in milliseconds.
  public var cursor: Int64 = 0
  /// Whether the first pass over the account's entries has finished.
  public var merged = false
  /// Where that pass stopped; nil before its first page.
  public var page: PageCursor?
  /// Ids of entries found here that still have to be uploaded.
  public var pending: [String] = []
  /// The account's retention as last known here.
  public var account = AccountDocument(retentionDays: 0, updatedAt: 0)
  /// An unfinished pass applying a retention; nil when none.
  public var restamp: Restamp?

  /// A state with the given progress; nothing done by default.
  public init(
    cursor: Int64 = 0,
    merged: Bool = false,
    page: PageCursor? = nil,
    pending: [String] = [],
    account: AccountDocument = AccountDocument(retentionDays: 0, updatedAt: 0),
    restamp: Restamp? = nil
  ) {
    self.cursor = cursor
    self.merged = merged
    self.page = page
    self.pending = pending
    self.account = account
    self.restamp = restamp
  }

  /// Saved state as text.
  public func toText() -> String {
    var object: [String: Any] = [
      "cursor": cursor,
      "merged": merged,
      "pending": pending,
      "account": [
        "retentionDays": account.retentionDays,
        "updatedAt": account.updatedAt,
        "stampedDays": account.stampedDays,
      ] as [String: Any],
    ]
    if let page {
      object["page"] = ["published": page.published, "id": page.id] as [String: Any]
    }
    if let restamp {
      object["restamp"] =
        [
          "retentionDays": restamp.retentionDays, "chosenAt": restamp.chosenAt,
          "after": restamp.after,
        ] as [String: Any]
    }
    let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return data.map { bytes in String(decoding: bytes, as: UTF8.self) } ?? "{}"
  }
}

/// What stays saved when sync stops for an account, as at sign-out.
///
/// Nothing, except an unfinished retention pass, which must still finish or entries keep an expiry
/// the account no longer wants.
public func stateAfterStop(_ state: SyncState) -> SyncState? {
  state.restamp.map { pass in SyncState(account: state.account, restamp: pass) }
}

/// Forget an account's sync progress on this device, all but an unfinished retention pass; see
/// `stateAfterStop(_:)`.
@MainActor
public func forgetProgress(_ preferences: any SyncPreferences, uid: String) {
  preferences.set(
    stateKey(uid), stateAfterStop(parseState(preferences.get(stateKey(uid))))?.toText())
}

/// The pass due under an account's choice: `pass`, the one under way, if that choice is its own, one
/// from the start in place of another choice's, whose pages may carry the wrong expiry, or when the
/// entries were last stamped with another retention, as when the device that chose it stopped
/// before finishing; nil when none is.
public func dueRestamp(_ pass: Restamp?, under account: AccountDocument) -> Restamp? {
  if let pass, pass.retentionDays == account.retentionDays, pass.chosenAt == account.updatedAt {
    pass
  } else if pass != nil || needsRestamp(account) {
    Restamp(retentionDays: account.retentionDays, chosenAt: account.updatedAt, after: "")
  } else {
    nil
  }
}

/// A pass setting the expiry of the account's entries to a retention, in document id order.
public struct Restamp: Sendable, Equatable {
  /// The retention being applied, in days; 0 for forever.
  public var retentionDays: Int
  /// When that retention was chosen, which tells it from the same one chosen again later; 0 in a pass
  /// saved before this was kept.
  public var chosenAt: Int64
  /// Id of the last entry done; empty before the first page.
  public var after: String

  /// A pass applying `retentionDays`, chosen at `chosenAt`, carrying on after the entry `after`.
  public init(retentionDays: Int, chosenAt: Int64, after: String) {
    self.retentionDays = retentionDays
    self.chosenAt = chosenAt
    self.after = after
  }
}

/// Storage key of an account's sync state.
public func stateKey(_ uid: String) -> String {
  "h-reader:sync:\(uid)"
}

/// Storage key of the account this device last synced with.
public let accountKey = "h-reader:sync-account"

private func string(_ object: [String: Any], _ name: String) -> String? {
  object[name] as? String
}

private func long(_ object: [String: Any], _ name: String) -> Int64? {
  numericValue(object[name]).map { number in clampedInt64(number.doubleValue) }
}

private func boolean(_ object: [String: Any], _ name: String) -> Bool? {
  if let value = object[name] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
    value.boolValue
  } else {
    nil
  }
}

/// Read saved state; anything unreadable starts over.
public func parseState(_ raw: String?) -> SyncState {
  let parsed = raw.flatMap { text in
    try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
  }
  if let value = parsed {
    let page = (value["page"] as? [String: Any]).flatMap { saved -> PageCursor? in
      if let published = long(saved, "published"), let id = string(saved, "id") {
        PageCursor(published: published, id: id)
      } else {
        nil
      }
    }
    let account = (value["account"] as? [String: Any]).flatMap { saved -> AccountDocument? in
      if let days = long(saved, "retentionDays"), let updatedAt = long(saved, "updatedAt") {
        AccountDocument(
          retentionDays: Int(clamping: days), updatedAt: updatedAt,
          stampedDays: Int(clamping: long(saved, "stampedDays") ?? 0))
      } else {
        nil
      }
    }
    let restamp = (value["restamp"] as? [String: Any]).flatMap { saved -> Restamp? in
      if let days = long(saved, "retentionDays"), let after = string(saved, "after") {
        Restamp(
          retentionDays: Int(clamping: days), chosenAt: long(saved, "chosenAt") ?? 0, after: after)
      } else {
        nil
      }
    }
    return SyncState(
      cursor: long(value, "cursor") ?? 0,
      merged: boolean(value, "merged") ?? false,
      page: page,
      pending: (value["pending"] as? [Any])?.compactMap { item in item as? String } ?? [],
      account: account ?? AccountDocument(retentionDays: 0, updatedAt: 0),
      restamp: restamp
    )
  } else {
    return SyncState()
  }
}

/// When the entry listener starts: the cursor less an overlap for clock skew; 0 for no cursor.
public func listenFrom(_ cursor: Int64, overlap: Int64) -> Int64 {
  cursor > 0 ? max(0, cursor - overlap) : 0
}

/// Whether signing in must wait for the person to choose: a different account than the one this
/// device last synced with, while the device still holds data.
///
/// One account's data is never uploaded into another.
public func needsChoice(lastUid: String, uid: String, hasData: Bool) -> Bool {
  !lastUid.isEmpty && lastUid != uid && hasData
}
