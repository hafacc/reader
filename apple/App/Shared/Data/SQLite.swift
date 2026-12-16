import Foundation
import SQLite3

/// A failure SQLite reported.
struct SQLiteError: Error, CustomStringConvertible {
  /// SQLite's result code.
  var code: Int32
  /// SQLite's message for it.
  var message: String

  var description: String { "SQLite error \(code): \(message)" }
}

// Tells SQLite to copy bound text before the call returns.
private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One open SQLite database; not safe to share between threads, so its owner serializes use.
final class SQLiteConnection {
  private let handle: OpaquePointer
  private var statements: [String: SQLiteStatement] = [:]

  /// Open, creating when missing, the database at `path`; ":memory:" for one in memory.
  init(path: String) throws {
    var opened: OpaquePointer?
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
    let code = sqlite3_open_v2(path, &opened, flags, nil)
    guard code == SQLITE_OK, let opened else {
      let message =
        opened.map { handle in String(cString: sqlite3_errmsg(handle)) } ?? "cannot open"
      sqlite3_close_v2(opened)
      throw SQLiteError(code: code, message: message)
    }
    handle = opened
  }

  deinit {
    statements = [:]
    sqlite3_close_v2(handle)
  }

  /// Run statements that take no values and return no rows.
  func execute(_ sql: String) throws {
    try check(sqlite3_exec(handle, sql, nil, nil, nil))
  }

  /// A prepared statement for `sql`, reused across calls and reset for new values.
  func statement(_ sql: String) throws -> SQLiteStatement {
    if let cached = statements[sql] {
      cached.reset()
      return cached
    } else {
      var prepared: OpaquePointer?
      try check(
        sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &prepared, nil))
      let statement = SQLiteStatement(handle: prepared!, connection: self)
      statements[sql] = statement
      return statement
    }
  }

  /// Run `work` in one transaction, rolled back when it throws.
  func transaction<Result>(_ work: () throws -> Result) throws -> Result {
    try execute("BEGIN IMMEDIATE")
    do {
      let result = try work()
      try execute("COMMIT")
      return result
    } catch {
      try? execute("ROLLBACK")
      throw error
    }
  }

  /// The integer the single row of `sql` starts with.
  func integer(_ sql: String) throws -> Int64 {
    let statement = try statement(sql)
    defer { statement.reset() }
    return try statement.step() ? statement.int64(0) : 0
  }

  /// Throw unless `code` reports success.
  func check(_ code: Int32) throws {
    if code != SQLITE_OK && code != SQLITE_ROW && code != SQLITE_DONE {
      throw SQLiteError(code: code, message: String(cString: sqlite3_errmsg(handle)))
    }
  }
}

/// A prepared statement: bind values from index 1, step, and read columns from index 0.
///
/// Reset it once done with its rows, even when stopping before the last or on an error: a
/// statement left mid-read keeps a read open, which locks out dropping a table and holds back the
/// write-ahead log's reset.
final class SQLiteStatement {
  private let handle: OpaquePointer
  private unowned let connection: SQLiteConnection

  fileprivate init(handle: OpaquePointer, connection: SQLiteConnection) {
    self.handle = handle
    self.connection = connection
  }

  deinit {
    sqlite3_finalize(handle)
  }

  /// Forget the last run and its values.
  func reset() {
    sqlite3_reset(handle)
    sqlite3_clear_bindings(handle)
  }

  /// Bind text.
  func bind(_ index: Int32, _ value: String) throws {
    try connection.check(
      sqlite3_bind_text(handle, index, value, Int32(value.utf8.count), transient))
  }

  /// Bind text, or null for nil.
  func bind(_ index: Int32, _ value: String?) throws {
    if let value {
      try bind(index, value)
    } else {
      try connection.check(sqlite3_bind_null(handle, index))
    }
  }

  /// Bind a whole number.
  func bind(_ index: Int32, _ value: Int64) throws {
    try connection.check(sqlite3_bind_int64(handle, index, value))
  }

  /// Bind a whole number.
  func bind(_ index: Int32, _ value: Int) throws {
    try bind(index, Int64(value))
  }

  /// Bind a flag as 0 or 1.
  func bind(_ index: Int32, _ value: Bool) throws {
    try bind(index, Int64(value ? 1 : 0))
  }

  /// Bind a floating-point number.
  func bind(_ index: Int32, _ value: Double) throws {
    try connection.check(sqlite3_bind_double(handle, index, value))
  }

  /// Advance to the next row; false when there are no more.
  func step() throws -> Bool {
    let code = sqlite3_step(handle)
    try connection.check(code)
    return code == SQLITE_ROW
  }

  /// Run to completion, then reset for the next values.
  func run() throws {
    defer { reset() }
    while try step() {}
  }

  /// A column's text; empty for null.
  func text(_ column: Int32) -> String {
    if let start = sqlite3_column_text(handle, column) {
      let length = Int(sqlite3_column_bytes(handle, column))
      return String(decoding: UnsafeBufferPointer(start: start, count: length), as: UTF8.self)
    } else {
      return ""
    }
  }

  /// A column's text; nil for null.
  func optionalText(_ column: Int32) -> String? {
    sqlite3_column_type(handle, column) == SQLITE_NULL ? nil : text(column)
  }

  /// A column's whole number.
  func int64(_ column: Int32) -> Int64 {
    sqlite3_column_int64(handle, column)
  }

  /// A column's whole number.
  func int(_ column: Int32) -> Int {
    Int(int64(column))
  }

  /// A column's flag.
  func bool(_ column: Int32) -> Bool {
    int64(column) != 0
  }

  /// A column's floating-point number.
  func double(_ column: Int32) -> Double {
    sqlite3_column_double(handle, column)
  }
}
