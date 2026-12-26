import Darwin
import Foundation

/// The single persisted snapshot; UI assets always live in the app bundle.
enum InventoryStore {
  static func decode(_ data: Data) throws -> Record {
    try InventorySnapshot.normalize(JSONSerialization.jsonObject(with: data))
  }

  static func save(_ value: Record, to url: URL) throws {
    try withWriteLock(at: url) { try write(value, to: url) }
  }

  /// Serialize snapshot writes independently of Homebrew command execution. The
  /// parent directory remains stable across atomic file replacements.
  private static func withWriteLock<T>(at url: URL, _ action: () throws -> T) throws -> T {
    let fd = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    while flock(fd, LOCK_EX) != 0 {
      if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    return try action()
  }

  static func markSecurityFailed(snapshotID: String, at url: URL) throws {
    try withWriteLock(at: url) {
      var snapshot = try load(url)
      guard snapshot["snapshotID"] as? String == snapshotID else { return }
      snapshot.removeValue(forKey: "securityRevision")
      snapshot["securityCheck"] = ["scope": "formulae", "status": "failed"]
      try write(snapshot, to: url)
    }
  }

  /// Trust applies to the Homebrew installation, including inventories saved by another instance.
  static func beginSecurityRecheck(revision: String, at url: URL) throws -> String? {
    try withWriteLock(at: url) {
      guard FileManager.default.fileExists(atPath: url.path) else { return nil }
      var snapshot = try load(url)
      snapshot.removeValue(forKey: "securityCheck")
      snapshot["securityRevision"] = revision
      try write(snapshot, to: url)
      return snapshot["snapshotID"] as? String
    }
  }

  static func saveSecurity(_ report: Record, snapshotID: String, revision: String, to url: URL,
    isCurrent: () -> Bool) throws {
    try withWriteLock(at: url) {
      guard isCurrent() else { return }
      var snapshot = try load(url)
      guard snapshot["snapshotID"] as? String == snapshotID,
        snapshot["securityRevision"] as? String == revision else { return }
      snapshot.removeValue(forKey: "securityRevision")
      snapshot["securityCheck"] = report
      try write(snapshot, to: url)
    }
  }

  private static func write(_ value: Record, to url: URL) throws {
    var snapshot = value
    snapshot["schemaVersion"] = 1
    let normalized = try InventorySnapshot.normalize(snapshot)
    let data = try JSONSerialization.data(withJSONObject: normalized)
    try data.write(to: url, options: .atomic)
  }

  static func load(_ url: URL) throws -> Record {
    try decode(Data(contentsOf: url))
  }
}
