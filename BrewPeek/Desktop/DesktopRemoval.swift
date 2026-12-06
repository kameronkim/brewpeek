import Darwin
import Foundation

struct DesktopRemoval {
  typealias Trash = (URL) throws -> URL
  typealias Restore = (URL, URL) throws -> Void
  static func remove(
    app: URL, reports: URL,
    library: URL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0],
    bundleID: String, preferences: UserDefaults = .standard,
    trash: Trash = { url in
      var destination: NSURL?
      try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
      guard let destination = destination else {
        throw InventoryError(
          message: NSLocalizedString("Could not determine the location in the Trash: ", comment: "")
            + url.path)
      }
      return destination as URL
    },
    restore: Restore = { from, to in try FileManager.default.moveItem(at: from, to: to) }
  ) throws {
    let fm = FileManager.default
    guard !bundleID.isEmpty, !bundleID.contains("/"), bundleID != ".", bundleID != "..",
      app.pathExtension == "app", reports.lastPathComponent == "BrewPeek" else {
      throw InventoryError(
        message: NSLocalizedString("Could not verify the paths to remove.", comment: ""))
    }
    let hasReports = fm.fileExists(atPath: reports.path)
    var lock: Int32 = -1
    if hasReports {
      let values = try reports.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
      guard values.isSymbolicLink != true, values.isDirectory == true else {
        throw InventoryError(
          message: NSLocalizedString(
            "Removal stopped because the data folder is not a regular directory.", comment: ""))
      }
      lock = open(
        reports.appendingPathComponent(".homebrew-report.lock").path, O_CREAT | O_RDWR, 0o600)
      guard lock >= 0 else {
        throw InventoryError(
          message: NSLocalizedString(
            "Removal stopped because the data folder could not be locked.", comment: ""))
      }
      guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        close(lock)
        throw InventoryError(
          message: NSLocalizedString(
            "The inventory is being collected. Please try again when it finishes.", comment: ""))
      }
    }
    defer {
      if lock >= 0 {
        flock(lock, LOCK_UN)
        close(lock)
      }
    }
    let related = ["Caches/" + bundleID, "HTTPStorages/" + bundleID, "Preferences/" + bundleID + ".plist"]
      .map { library.appendingPathComponent($0) }
    let targets = [app] + (hasReports ? [reports] : []) + related.filter { fm.fileExists(atPath: $0.path) }
    var moved: [(original: URL, trashed: URL)] = []
    do {
      for target in targets { moved.append((target, try trash(target))) }
    } catch {
      var errors = [error.localizedDescription]
      for item in moved.reversed() {
        do { try restore(item.trashed, item.original) }
        catch { errors.append(item.trashed.path + " — " + error.localizedDescription) }
      }
      throw InventoryError(message: errors.joined(separator: "\n"))
    }
    preferences.removePersistentDomain(forName: bundleID)
  }
}
