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

  /// Never advance the full inventory's timestamp or security revision for an outdated-only check.
  static func applyMenuUpdates(_ updates: Inventory.Updates, to url: URL) throws -> (snapshot: Record, changed: Bool)? {
    try withWriteLock(at: url) {
      guard let fingerprint = updates.fingerprint, var snapshot = try? load(url),
        fingerprint == snapshot["installationFingerprint"] as? String,
        var formulae = snapshot["formulae"] as? [Record], var casks = snapshot["casks"] as? [Record]
      else { return nil }
      var changed = false
      func apply(_ version: String?, to package: inout Record) {
        if version != package["availableVersion"] as? String { changed = true }
        package["availableVersion"] = version
      }
      for index in formulae.indices {
        guard let name = formulae[index]["id"] as? String, let id = HomebrewPackageName(id: name) else { return nil }
        apply(updates.formulae[id], to: &formulae[index])
      }
      let names = Dictionary(grouping: casks, by: { $0["name"] as? String })
      for index in casks.indices {
        guard let name = casks[index]["id"] as? String, let id = HomebrewPackageName(id: name) else { return nil }
        let version = Inventory.caskVersion(in: updates.casks, for: id, unique: names[id.token]?.count == 1)
        apply(version, to: &casks[index])
      }
      guard changed else { return (snapshot, false) }
      snapshot["formulae"] = formulae
      snapshot["casks"] = casks
      try write(snapshot, to: url)
      return (snapshot, true)
    }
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
    var normalized = try InventorySnapshot.normalize(snapshot)

    // BrewPeek 0.7.1 requires this field when opening a shared cache.
    if var environment = normalized["environment"] as? Record,
      (environment["updated"] as? String)?.isEmpty != false {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyy.MM.dd HH:mm z"
      environment["updated"] = formatter.string(from: Date())
      normalized["environment"] = environment
    }

    let data = try JSONSerialization.data(withJSONObject: normalized)
    try data.write(to: url, options: .atomic)
  }

  static func load(_ url: URL) throws -> Record {
    try decode(Data(contentsOf: url))
  }
}
