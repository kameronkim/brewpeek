import Darwin
import Foundation
import MenuBarKit

extension PackageCheck {
  var displayTime: PackageCheckTime? {
    guard let snapshotID, let checkedAt else { return nil }
    return PackageCheckTime(snapshotID: snapshotID, date: checkedAt)
  }
}

extension MenuBar {
  /// Package operations update the count without starting a new metadata lifetime.
  @discardableResult
  func publish(_ snapshot: Record, checkedAt newCheck: Date? = nil,
    keepingScheduleOf previous: PackageCheck? = nil) -> PackageCheck? {
    guard enabled else { return nil }
    guard let state = snapshot["updateCheck"] as? Record, state["status"] as? String == "succeeded" else {
      return markFailed()
    }
    let checkedAt = newCheck ?? previous?.checkedAt ??
      (state["lastSuccessAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
    func available(_ key: String) -> [String: String] {
      var versions: [String: String] = [:]
      for row in snapshot[key] as? [Record] ?? [] {
        guard let version = row["availableVersion"] as? String, !version.isEmpty,
          let raw = row["id"] as? String, let id = HomebrewPackageName(id: raw) else { continue }
        versions[id.qualifiedName] = version
      }
      return versions
    }
    let formulae = available("formulae")
    let casks = available("casks")
    let versions = (snapshot["installationFingerprint"] as? String).map {
      PackageCheck.Versions(fingerprint: $0, formulae: formulae, casks: casks)
    }
    var check = PackageCheck(checkedAt: checkedAt, count: formulae.count + casks.count,
      versions: versions, snapshotID: snapshot["snapshotID"] as? String)
    check.failedAt = previous?.failedAt
    record(check)
    return check
  }
}

extension Inventory {
  /// The helper cannot start new commands once the foreground app is visible.
  /// Let one already in progress finish before entering the usual nonblocking lock.
  func waitForMenuCheck(_ menu: MenuBar) throws {
    guard menu.enabled else { return }
    let fd = open(menu.directory.appendingPathComponent(".menu-work.lock").path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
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
  func checkForMenu(at output: URL, windowIsActive: (() -> Bool)? = nil,
    canStart: () -> Bool = { true }) throws -> PackageCheck? {
    let menu = MenuBar(directory: output.deletingLastPathComponent())
    guard menu.enabled else { return nil }
    return try HomebrewOperationLock.withLock(at: output, lockName: ".menu-work.lock") {
      guard canStart(), menu.enabled else { return nil }
      return try HomebrewOperationLock.withLock(at: output) {
        try checkCancellation()
        if windowIsActive != nil, menu.read() == PackageCheck(), let saved = try? InventoryStore.load(output),
          InventoryFreshness.hasRecentMetadata(saved, brew: brew) {
          // Enabling the menu just after a refresh should not run the same queries again.
          menu.publish(saved)
          return nil
        }
        let updates = checkUpdates()
        try checkCancellation()
        guard menu.enabled else { return nil }
        let signature = updates.fingerprint
        guard updates.state["status"] as? String == "succeeded",
          signature == InventoryFreshness.fingerprint(brew: brew) else {
          return menu.markFailed()
        }
        // A bare Cask token may refer to more than one tap. Both processes must use
        // the same installed identities when the fingerprint still matches.
        if let applied = try InventoryStore.applyMenuUpdates(updates, to: output) {
          let check = menu.publish(applied.snapshot, checkedAt: Date())
          return windowIsActive != nil && !applied.changed ? nil : check
        }
        if windowIsActive?() == true {
          // Reconcile now, while the live outdated result still belongs to this operation.
          let snapshot = try collectAndSave(at: output, previous: try? InventoryStore.load(output),
            menuUpdates: .live(updates))
          return menu.publish(snapshot)
        }
        let versions = signature.map {
          PackageCheck.Versions(fingerprint: $0,
            formulae: Dictionary(uniqueKeysWithValues: updates.formulae.map { ($0.key.fullName, $0.value) }),
            casks: updates.casks)
        }
        let result = PackageCheck(checkedAt: Date(), count: updates.formulae.count + updates.casks.count, versions: versions)
        menu.record(result)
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
