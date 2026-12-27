import Foundation

/// Only a successful metadata refresh can start a new reuse window.
enum InventoryFreshness {
  static let lifetime: TimeInterval = 15 * 60

  static func canReuse(_ snapshot: Record, brew: String, now: Date = Date(), verifiedMenuFingerprint: String? = nil) -> Bool {
    guard let security = snapshot["securityCheck"] as? Record,
      let status = security["status"] as? String, status != "failed" else { return false }
    return hasRecentMetadata(snapshot, brew: brew, now: now, verifiedMenuFingerprint: verifiedMenuFingerprint)
  }

  static func hasRecentMetadata(_ snapshot: Record, brew: String, now: Date = Date(),
    verifiedMenuFingerprint: String? = nil) -> Bool {
    guard let id = snapshot["snapshotID"] as? String, !id.isEmpty,
      let updates = snapshot["updateCheck"] as? Record, updates["status"] as? String == "succeeded",
      let timestamp = updates["lastSuccessAt"] as? String,
      let signature = snapshot["installationFingerprint"] as? String
    else { return false }
    // Only an independently validated menu check may supply metadata older than 15 minutes.
    let collection = verifiedMenuFingerprint == nil ? nil : updates["collectedAt"] as? String
    guard let checked = ISO8601DateFormatter().date(from: collection ?? timestamp) else { return false }
    let age = now.timeIntervalSince(checked)
    return age >= 0 && age < lifetime && signature == (verifiedMenuFingerprint ?? fingerprint(brew: brew))
  }

  /// Sample only the installation located via brew, never a path from saved JSON.
  /// A missing path is a state of its own. Unreadable paths disable reuse.
  static func fingerprint(brew: String) -> String? {
    guard brew.hasPrefix("/"), brew.hasSuffix("/bin/brew") else { return nil }
    let prefix = String(brew.dropLast("/bin/brew".count))
    var files: [String: [Int64]] = [:]

    func record(_ path: String, optional: Bool = false) -> InventoryFingerprint.FileKind? {
      guard let state = InventoryFingerprint.FileState(path, allowMissing: optional) else { return nil }
      files[path] = state.fields
      return state.kind
    }

    func directories(_ path: String) -> [String]? {
      guard let root = record(path, optional: true) else { return nil }
      if root == .missing { return [] }
      guard root == .directory,
        let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }

      var result: [String] = []
      for name in names {
        let child = path + "/" + name
        switch record(child) {
        case .directory: result.append(child)
        case .other: break
        case .symbolicLink, .missing, nil: return nil
        }
      }
      return result
    }

    guard record(brew) != nil, let racks = directories(prefix + "/Cellar"),
      let casks = directories(prefix + "/Caskroom") else { return nil }
    for rack in racks {
      guard let kegs = directories(rack) else { return nil }
      for keg in kegs {
        guard record(keg + "/INSTALL_RECEIPT.json", optional: true) != nil else { return nil }
      }
    }
    for cask in casks {
      guard record(cask + "/.metadata/INSTALL_RECEIPT.json", optional: true) != nil else { return nil }
    }
    for relative in ["opt", "var/homebrew/linked", "var/homebrew/pinned", ".git/config", "Library/Homebrew"] {
      guard record(prefix + "/" + relative, optional: true) != nil else { return nil }
    }
    guard directories(prefix + "/Library/Taps") != nil else { return nil }
    return InventoryFingerprint.digest(files)
  }
}
