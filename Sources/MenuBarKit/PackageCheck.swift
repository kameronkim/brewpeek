import Foundation

/// A package check is independent of the report's inventory and security lifetimes.
package struct PackageCheck: Codable, Equatable {
  package static let interval: TimeInterval = 6 * 3600
  package static let retry: TimeInterval = 30 * 60
  package static let deferBusy: TimeInterval = 5 * 60

  package struct Versions: Codable, Equatable {
    package let fingerprint: String
    package let formulae: [String: String]
    package let casks: [String: String]

    package init(fingerprint: String, formulae: [String: String], casks: [String: String]) {
      self.fingerprint = fingerprint
      self.formulae = formulae
      self.casks = casks
    }
  }

  package let checkedAt: Date?
  package let count: Int?
  package let versions: Versions?
  package let snapshotID: String?
  package var failedAt: Date?

  package init(checkedAt: Date? = nil, count: Int? = nil, versions: Versions? = nil, snapshotID: String? = nil) {
    self.checkedAt = checkedAt
    self.count = count
    self.versions = versions
    self.snapshotID = snapshotID
  }

  package func nextCheck(now: Date, deferredUntil: Date? = nil) -> Date {
    // A deferred manual check can be due well before the regular six-hour interval.
    if let deferredUntil {
      return deferredUntil.timeIntervalSince(now) > Self.deferBusy ? now : max(now, deferredUntil)
    }
    guard let date = failedAt ?? checkedAt, date <= now else { return now }
    return max(now, date.addingTimeInterval(failedAt == nil ? Self.interval : Self.retry))
  }
}

/// Compare notifications with the last disk value, not with a failure held only in memory.
package struct PackageCheckSchedule {
  package enum Fallback { case none, busy, failed }

  package private(set) var stored = PackageCheck()
  package private(set) var result = PackageCheck()
  package private(set) var deferredUntil: Date?

  package init() {}

  package mutating func receive(_ check: PackageCheck, fallback: Fallback = .none, now: Date = Date()) {
    if check != stored {
      stored = check
      deferredUntil = nil
      if check != PackageCheck() {
        result = check
        return
      }
    }
    switch fallback {
    case .none: break
    case .busy: deferredUntil = now.addingTimeInterval(PackageCheck.deferBusy)
    case .failed:
      deferredUntil = nil
      result.failedAt = now
    }
  }
}

extension MenuBar {
  private var result: URL { directory.appendingPathComponent("menu-updates.json") }

  package func read() -> PackageCheck {
    guard enabled, let data = try? Data(contentsOf: result),
      let check = try? JSONDecoder().decode(PackageCheck.self, from: data),
      (check.count ?? 0) >= 0 else { return PackageCheck() }
    return check
  }

  package func save(_ check: PackageCheck) throws {
    guard enabled else { return }
    try JSONEncoder().encode(check).write(to: result, options: .atomic)
    notify()
  }

  /// A failed sidecar write must not turn a successful inventory refresh into an error.
  package func record(_ check: PackageCheck) {
    do { try save(check) }
    catch {
      NSLog("Could not save the menu bar count: %@", error.localizedDescription)
      notify(storageFailure: true)
    }
  }

  @discardableResult
  package func markFailed(now: Date = Date()) -> PackageCheck {
    var check = read()
    check.failedAt = now
    record(check)
    return check
  }
}
