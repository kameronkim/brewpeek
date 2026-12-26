import Darwin
import Foundation
import MenuBarKit

extension MenuBar {
  /// Package operations update the count without starting a new metadata lifetime.
  func publish(_ snapshot: Record) {
    guard enabled else { return }
    guard let state = snapshot["updateCheck"] as? Record, state["status"] as? String == "succeeded" else {
      markFailed()
      return
    }
    let checkedAt = (state["lastSuccessAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
    let count = ["formulae", "casks"].reduce(0) { total, key in
      total + (snapshot[key] as? [Record] ?? []).filter { ($0["availableVersion"] as? String)?.isEmpty == false }.count
    }
    do { try save(PackageCheck(checkedAt: checkedAt, count: count)) }
    catch { NSLog("Could not save the menu bar count: %@", error.localizedDescription) }
  }
}

extension Inventory {
  /// The helper cannot start new commands once the foreground app is visible.
  /// Let one already in progress finish before entering the usual nonblocking lock.
  func waitForMenuCheck(_ menu: MenuBar) throws {
    guard menu.enabled else { return }
    let fd = open(menu.directory.appendingPathComponent(".menu-work.lock").path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return }
    defer { close(fd) }
    let deadline = ProcessInfo.processInfo.systemUptime + 190
    while flock(fd, LOCK_SH | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK, ProcessInfo.processInfo.systemUptime < deadline else { break }
      try checkCancellation()
      Thread.sleep(forTimeInterval: 0.1)
    }
  }

  /// The only background Homebrew commands are update and outdated.
  func checkForMenu(at output: URL, canStart: () -> Bool = { true }) throws -> PackageCheck? {
    let menu = MenuBar(directory: output.deletingLastPathComponent())
    guard menu.enabled else { return nil }
    return try HomebrewOperationLock.withLock(at: output, lockName: ".menu-work.lock") {
      guard canStart(), menu.enabled else { return nil }
      return try HomebrewOperationLock.withLock(at: output) {
        let updates = checkUpdates()
        try checkCancellation()
        guard menu.enabled else { return nil }
        guard updates.state["status"] as? String == "succeeded" else {
          menu.markFailed()
          return menu.read()
        }
        let signature = updates.fingerprint
        guard signature == InventoryFreshness.fingerprint(brew: brew) else {
          menu.markFailed()
          return menu.read()
        }
        let versions = signature.map {
          PackageCheck.Versions(fingerprint: $0,
            formulae: Dictionary(uniqueKeysWithValues: updates.formulae.map { ($0.key.fullName, $0.value) }),
            casks: updates.casks)
        }
        let result = PackageCheck(checkedAt: Date(), count: updates.formulae.count + updates.casks.count, versions: versions)
        try menu.save(result)
        return result
      }
    }
  }

  func reusableUpdates(_ check: PackageCheck, now: Date = Date()) -> Updates? {
    guard check.failedAt == nil, let saved = check.versions, let date = check.checkedAt,
      date <= now, check.nextCheck(now: now) > now,
      check.count == saved.formulae.count + saved.casks.count,
      saved.fingerprint == InventoryFreshness.fingerprint(brew: brew) else { return nil }
    var formulae: [HomebrewPackageName: String] = [:]
    for (name, version) in saved.formulae {
      guard HomebrewPackageName.isValid(name), !version.isEmpty,
        formulae.updateValue(version, forKey: .formula(name)) == nil else { return nil }
    }
    guard saved.casks.allSatisfy({ HomebrewPackageName.isValid($0.key) && !$0.value.isEmpty }) else { return nil }
    let state: Record = ["status": "succeeded", "lastSuccessAt": ISO8601DateFormatter().string(from: date)]
    return (formulae, saved.casks, state, saved.fingerprint)
  }
}
